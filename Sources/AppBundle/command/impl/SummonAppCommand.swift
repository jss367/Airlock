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

        guard let installedApp = findApp(named: appName, installed: installedApps, running: runningAppInfo()) else {
            return io.err("App '\(appName)' not found among installed or running applications")
        }

        if args.newWindow {
            launchNewInstance(installedApp)
            return true
        }

        let overrideBehavior: AppBehavior? = if args.bringHere { .bring } else if args.newWindowIfAbsent { .newWindow } else { nil }
        return try await Self.activate(installedApp, overrideBehavior: overrideBehavior, io: io)
    }

    @MainActor
    static func activate(_ installedApp: InstalledAppInfo, overrideBehavior: AppBehavior? = nil, io: CmdIo) async throws -> Bool {
        let id = installedApp.bundleIdentifier
        let rule = overrideBehavior ?? id.flatMap { config.appBehavior[$0] }
        let home = id.flatMap { config.appWorkspaces[$0] }
        let target = home.map { Workspace.get(byName: $0) } ?? focus.workspace
        let managedPids: Set<pid_t> = id.map { bundleId in
            Set(MacApp.allAppsMap.values.filter { $0.rawAppBundleId == bundleId }.map(\.pid))
        } ?? []
        // --bring-here overrides a pin for an existing window. New windows still follow their assignment.
        let action = summonAppAction(managedPids: managedPids, workspace: overrideBehavior == .bring ? focus.workspace : target,
                                     behavior: rule, assigned: home != nil)
        switch action {
            case .summon(let window, let destination):
                guard checkWorkspaceCanBeFocused(destination, io) else { return false }
                return summonAppWindow(window, to: destination, io: io)
            case .open, .openNewWindow:
                guard checkWorkspaceCanBeFocused(target, io) else { return false }
                if target !== focus.workspace { _ = target.focusWorkspace() }
                if rule == .project, let folder = target.projectFolder {
                    _ = try await NSWorkspace.shared.open([folder], withApplicationAt: installedApp.url, configuration: .init())
                    return true
                }
                if case .openNewWindow = action {
                    return try await openNewWindow(appName: installedApp.name, pids: managedPids, on: target, io: io)
                }
                openApp(installedApp)
                return true
        }
    }

    /// Asks the running app for a new window through its menu bar, so the app's other windows stay on their
    /// workspaces. The window lands on the focused workspace when Airlock detects it.
    @MainActor
    static func openNewWindow(appName: String, pids: Set<pid_t>, on workspace: Workspace, io: CmdIo) async throws -> Bool {
        // The title is English only. Menu items carry no locale-independent action name in Accessibility, and the
        // shortcut differs between apps (Cmd+N in Chrome, Shift+Cmd+N in VS Code), so it can't stand in for the title.
        let apps = pids.sorted().compactMap { MacApp.allAppsMap[$0] }
        let titles = newWindowMenuTitles(appName: appName)
        for app in apps {
            for title in titles {
                // Set before pressing: the new window can be detected as soon as this task suspends.
                summonedWindowRequest = SummonedWindowRequest(pid: app.pid, workspace: workspace, deadline: .now + summonedWindowTimeout)
                if try await app.pressMenuBarItem(titled: title) { return true }
            }
        }
        summonedWindowRequest = nil
        let quoted = titles.map { "'\($0)'" }.joined(separator: " or ")
        return io.err("\(appName) has no enabled menu item titled \(quoted) (the title must be in English)")
    }

    /// Starts another process of the app, even if one is running. Only --new-window asks for this: an app that
    /// allows one copy at a time, such as iTerm2, answers it with an "already running" dialog
    private func launchNewInstance(_ app: InstalledAppInfo) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        // Without this, a running app is only re-activated and no new window appears
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: app.url, configuration: config)
    }

    /// Launches the app, or activates it if it is running. Like a click on its Dock icon, activating a running app
    /// asks it to reopen, and most apps open a window if they have none
    @MainActor private static func openApp(_ app: InstalledAppInfo) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: app.url, configuration: config)
    }
}

/// Menu item titles that open a new window, in the order summon-app tries them. Most apps say "New Window";
/// some name themselves, as Finder's "New Finder Window" does.
func newWindowMenuTitles(appName: String) -> [String] {
    ["New Window", "New \(appName) Window"]
}

enum SummonAppAction {
    /// Raise the selected window, moving it only if its workspace differs from the destination.
    case summon(Window, to: Workspace)
    /// Choose New Window from the app's menu bar
    case openNewWindow
    /// Launch the app, or activate it if it is running
    case open
}

/// `managedPids` are the app's processes whose windows Airlock manages. An app can be running without being among
/// them: it may still be launching, or it may not answer Accessibility requests because it hangs. So no managed
/// process doesn't mean the app isn't running, and `.open` must never start a second copy of it
@MainActor
func summonAppAction(managedPids: Set<pid_t>, workspace: Workspace, behavior: AppBehavior? = nil, assigned: Bool = false) -> SummonAppAction {
    guard !managedPids.isEmpty else { return .open }
    let appWindows = windowsByFocusRecency(Workspace.all.flatMap { $0.allLeafWindowsRecursive.filter { managedPids.contains($0.app.pid) } })
    if let local = appWindows.first(where: { $0.nodeWorkspace == workspace }) { return .summon(local, to: workspace) }
    if behavior == .newWindow || behavior == .project { return .openNewWindow }
    guard let recent = appWindows.first else { return .open }
    // Visibility belongs to the workspace. A fully covered window still has a place on screen.
    if !assigned {
        if behavior == .visit, let source = recent.nodeWorkspace { return .summon(recent, to: source) }
        if behavior == nil, let visible = appWindows.first(where: { $0.nodeWorkspace?.isVisible == true }),
           let source = visible.nodeWorkspace
        {
            return .summon(visible, to: source)
        }
    }
    return .summon(recent, to: workspace)
}

/// Existing-window path, separate from app discovery and launching so it can be tested with synthetic windows.
@MainActor
func summonAppWindow(_ window: Window, to workspace: Workspace, io: CmdIo) -> Bool {
    let moving = window.nodeWorkspace != workspace
    guard !moving || config.enableWindowManagement else {
        return reportWindowManagementIsOff(io, "Summoning an app window to another workspace")
    }
    // Cmd-H moves the app's windows into a hidden container. An explicit summon is a request to
    // show the app again, even when automatically unhiding apps is disabled.
    if window.parent is MacosHiddenAppsWindowsContainer, let source = window.nodeWorkspace {
        window.unhideMacosApp()
        let wasTiling = window.parentKindOutsideMacosState == .tilingContainer
        window.layoutReason = .standard
        let parent: NonLeafTreeNodeObject = wasTiling ? source.rootTilingContainer : source
        window.bind(to: parent, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
    } else if window.isMacosAppHidden {
        window.unhideMacosApp()
    }
    if !moving {
        return focusSummonedWindow(window)
    }
    guard window.layoutReason == .standard, window.parent is Workspace || window.parent is TilingContainer else {
        return io.err("Cannot bring a minimized or native fullscreen window here")
    }
    rememberSummon(window)
    _ = window.bindAsFloatingWindow(to: workspace)
    return focusSummonedWindow(window)
}

@MainActor
private func focusSummonedWindow(_ window: Window) -> Bool {
    guard window.focusWindow() else { return false }
    SessionFocus.current?.windowToRaise = window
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
    window.nativeFocus(raise: true)
}

@MainActor
func bringWindowHere(_ window: Window) {
    let io = CmdIo(stdin: .emptyStdin)
    if !summonAppWindow(window, to: focus.workspace, io: io) {
        MessageModel.shared.message = Message(description: "Can't Bring Window Here", body: io.stderr.joined(separator: "\n"))
    }
}
