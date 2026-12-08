import AppKit
import Common

struct SummonAppCommand: Command {
    let args: SummonAppCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = true

    func run(_ env: CmdEnv, _ io: CmdIo) async throws -> Bool {
        let appName = args.appName.val
        let installedApps = await discoverInstalledAppInfo()
        try Task.checkCancellation()
        try validateInheritedEnableIntent()

        guard let installedApp = installedApps.first(where: { $0.name.localizedCaseInsensitiveCompare(appName) == .orderedSame }) else {
            return io.err("App '\(appName)' not found among installed applications")
        }

        if args.newWindow {
            launchNewInstance(installedApp)
            return true
        }

        // Check if the app is already running and has windows. --new-window can start several
        // processes for one bundle id, so look at every matching process, not the first one
        let runningPids: Set<pid_t> = installedApp.bundleIdentifier.map { bundleId in
            Set(MacApp.allAppsMap.values.filter { $0.rawAppBundleId == bundleId }.map(\.pid))
        } ?? []

        if !runningPids.isEmpty {
            // App is running — find its windows
            let appWindows = Workspace.all
                .flatMap { ws in ws.allLeafWindowsRecursive.filter { runningPids.contains($0.app.pid) } }

            let currentWorkspace = focus.workspace
            let windowOnCurrentWs = appWindows.first { $0.nodeWorkspace == currentWorkspace }

            if args.newWindowIfAbsent && windowOnCurrentWs == nil {
                return try await openNewWindow(appName: appName, pids: runningPids, on: currentWorkspace, io: io)
            }
            if let window = windowOnCurrentWs ?? appWindows.first {
                return summonAppWindow(window, to: currentWorkspace, io: io)
            } else {
                // Running but no windows — launch a new instance
                launchNewInstance(installedApp)
            }
        } else {
            launchNewInstance(installedApp)
        }

        return true
    }

    /// Asks the running app for a new window through its menu bar, so the app's other windows stay on their
    /// workspaces. The window lands on the focused workspace when Airlock detects it.
    @MainActor
    private func openNewWindow(appName: String, pids: Set<pid_t>, on workspace: Workspace, io: CmdIo) async throws -> Bool {
        // The title is English only. Menu items carry no locale-independent action name in Accessibility, and the
        // shortcut differs between apps (Cmd+N in Chrome, Shift+Cmd+N in VS Code), so it can't stand in for the title.
        let apps = pids.sorted().compactMap { MacApp.allAppsMap[$0] }
        for app in apps {
            // Set before pressing: the new window can be detected as soon as this task suspends.
            summonedWindowRequest = SummonedWindowRequest(pid: app.pid, workspace: workspace, deadline: .now + summonedWindowTimeout)
            if try await app.pressMenuBarItem(titled: "New Window") { return true }
        }
        summonedWindowRequest = nil
        return io.err("\(appName) has no enabled menu item titled 'New Window' (the title must be in English)")
    }

    private func launchNewInstance(_ app: InstalledAppInfo) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        // Without this, a running app is only re-activated and no new window appears
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: app.url, configuration: config)
    }
}

/// Existing-window path, separate from app discovery and launching so it can be tested with synthetic windows.
@MainActor
func summonAppWindow(_ window: Window, to workspace: Workspace, io: CmdIo) -> Bool {
    if window.nodeWorkspace == workspace {
        _ = window.focusWindow()
        return true
    }
    guard config.enableWindowManagement else {
        return reportWindowManagementIsOff(io, "Summoning an app window to another workspace")
    }
    // The session focuses natively after layout moves the window, avoiding a premature workspace pull.
    _ = window.bindAsFloatingWindow(to: workspace)
    _ = window.focusWindow()
    return true
}

/// A window that summon-app asked an app to open. Airlock focuses it when it appears, because an app that isn't
/// frontmost can open the window behind the focused one.
struct SummonedWindowRequest {
    let pid: pid_t
    let workspace: Workspace
    let deadline: Date
}

let summonedWindowTimeout: TimeInterval = 5
@MainActor var summonedWindowRequest: SummonedWindowRequest? = nil

/// Called once for each newly detected window, after on-window-detected callbacks have run.
@MainActor
func focusIfSummonedWindow(_ window: Window, now: Date = .now) {
    guard let request = summonedWindowRequest else { return }
    if now >= request.deadline {
        summonedWindowRequest = nil
        return
    }
    guard window.app.pid == request.pid else { return }
    summonedWindowRequest = nil
    // Skip if a callback moved the window away or the user has left the workspace since summoning.
    guard window.nodeWorkspace == request.workspace, focus.workspace == request.workspace else { return }
    _ = window.focusWindow()
    window.nativeFocus()
}
