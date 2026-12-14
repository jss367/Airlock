import AppKit
import Common

@MainActor let raycastAppLaunches = RaycastAppLaunches()

/// Raycast does not expose which search result it launched. A Return delivered to Raycast
/// arms one activation, on the workspace where Return was pressed. Popup dismissal and a
/// transient return to the original window do not spend it.
@MainActor
final class RaycastAppLaunches {
    private struct Request {
        let id = UUID()
        let workspaceName: String
        let windowId: UInt32?
        var deadline: ContinuousClock.Instant
        var openingPid: pid_t?
    }

    private let now: () -> ContinuousClock.Instant
    private var request: Request?
    private var openingTask: Task<Void, Never>?

    init(now: @escaping () -> ContinuousClock.Instant = { ContinuousClock().now }) {
        self.now = now
    }

    func reset() {
        if let pid = request?.openingPid, summonedWindowRequest?.pid == pid { summonedWindowRequest = nil }
        request = nil
        openingTask?.cancel()
        openingTask = nil
    }

    func markReturn(sourceAppBundleId: String?) {
        reset()
        guard sourceAppBundleId == "com.raycast.macos", isActive else { return }
        request = Request(workspaceName: focus.workspace.name, windowId: focus.windowOrNil?.windowId,
                          deadline: now().advanced(by: .seconds(1)))
    }

    private var isActive: Bool {
        sessionCoordinator.isEnabled && config.enableWindowManagement && config.raycastAppLaunches && !isStartup
    }

    /// nil leaves ordinary focus handling in charge. false holds the original workspace while
    /// New Window is being requested. true means the launch was handled here.
    func handleFocus(
        _ window: Window?,
        isBrowser: @MainActor (Window) -> Bool = isWebBrowser,
        openWindow: @escaping @MainActor (Window, Workspace) async throws -> Bool = openRaycastAppWindow,
    ) -> Bool? {
        guard var pending = request else { return nil }
        guard isActive, now() < pending.deadline, focus.workspace.name == pending.workspaceName else {
            reset()
            return nil
        }
        guard let window, !(window.parent is MacosPopupWindowsContainer), window.app.rawAppBundleId != "com.raycast.macos" else { return nil }
        // Raycast can briefly restore its previous app before opening the selected application.
        guard window.windowId != pending.windowId else { return nil }
        if let pid = pending.openingPid {
            guard window.app.pid == pid else { reset(); return nil }
            // Until a new window arrives, repeated activations of the old browser window must
            // not switch workspaces, including with focus protection off or shared workspaces.
            guard window.nodeWorkspace?.name == pending.workspaceName else { return false }
            request = nil
            return focusWindow(window)
        }
        _ = consumeLaunchKeyPress()
        let id = window.app.rawAppBundleId
        let rule = id.flatMap { config.appBehavior[$0] } ?? (isBrowser(window) ? .newWindow : .bring)
        // Explicit assignments and nonlocal preferences belong to summon-app. Raycast's inferred
        // intent must not open project folders or override an assigned workspace.
        guard id.flatMap({ config.appWorkspaces[$0] }) == nil, rule != .project else { reset(); return nil }
        if rule == .visit {
            request = nil
            return focusWindow(window)
        }
        let workspace = focus.workspace
        let local = workspace.allLeafWindowsRecursive
            .filter { $0.app.pid == window.app.pid && $0.layoutReason == .standard && !$0.staysHiddenByMacos }
            .max(by: { $0.focusRecency < $1.focusRecency })
        if let local {
            request = nil
            return focusWindow(local)
        }
        if rule == .bring {
            request = nil
            guard window.layoutReason == .standard, let from = window.nodeWorkspace else { return nil }
            RecentActivity.shared.record(window, from: from.name, current: workspace.name, pulled: true)
            rememberSummon(window)
            let target: NonLeafTreeNodeObject = window.isFloating ? workspace : workspace.rootTilingContainer
            window.bind(to: target, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
            logEvent(WindowPulledRecord(mode: config.activePreventFocusStealing.rawValue, windowId: window.windowId,
                                        appBundleId: id, fromWorkspace: from.name, toWorkspace: workspace.name))
            return focusWindow(window)
        }
        // Run independently of refresh coalescing: the activation/new-window notifications caused
        // by the menu press must not cancel the operation that requested them.
        pending.openingPid = window.app.pid
        pending.deadline = now().advanced(by: .seconds(5))
        request = pending
        let requestId = pending.id
        let admission = RunSessionGuard.enabled
        openingTask = Task {
            var didRequestWindow = false
            defer {
                if !didRequestWindow, self.request?.id == requestId { self.reset() }
            }
            await withErrorReporting("Opening an app from Raycast", userMessage: "Airlock could not open a window on this workspace.") {
                try await runLightSession(.appLauncher, admission, syncFocusBeforeBody: false, beforeEffects: {
                    try Task.checkCancellation()
                    guard self.isActive, focus.workspace === workspace else { throw CancellationError() }
                }) {
                    guard self.request?.id == requestId else { return }
                    didRequestWindow = try await openWindow(window, workspace)
                }
            }
        }
        return false
    }

    private func focusWindow(_ window: Window) -> Bool {
        let result = window.focusWindow()
        if result {
            window.nativeFocus()
            focusEvents.lastKnownNativeFocusedWindowId = window.windowId
        }
        return result
    }
}

/// Browser registration, rather than a fixed list of product names, also covers new browsers
/// and alternate release channels. Tests can supply the same Info.plist declarations directly.
func declaresWebURLScheme(_ info: [String: Any]) -> Bool {
    let types = info["CFBundleURLTypes"] as? [[String: Any]] ?? []
    return types.contains { type in
        (type["CFBundleURLSchemes"] as? [String] ?? []).contains { ["http", "https"].contains($0.lowercased()) }
    }
}

@MainActor private func isWebBrowser(_ window: Window) -> Bool {
    guard let path = window.app.bundlePath, let info = Bundle(path: path)?.infoDictionary else { return false }
    return declaresWebURLScheme(info)
}

@MainActor private func openRaycastAppWindow(_ window: Window, on workspace: Workspace) async throws -> Bool {
    let io = CmdIo(stdin: .emptyStdin)
    let result = try await SummonAppCommand.openNewWindow(appName: window.app.name ?? "App", pids: [window.app.pid], on: workspace, io: io)
    if !result { MessageModel.shared.message = Message(description: "Can't Open Window", body: io.stderr.joined(separator: "\n")) }
    return result
}
