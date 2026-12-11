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

        // --new-window can start several processes for one bundle id, so look at every matching process
        let managedPids: Set<pid_t> = installedApp.bundleIdentifier.map { bundleId in
            Set(MacApp.allAppsMap.values.filter { $0.rawAppBundleId == bundleId }.map(\.pid))
        } ?? []
        let currentWorkspace = focus.workspace
        switch summonAppAction(managedPids: managedPids, newWindowIfAbsent: args.newWindowIfAbsent, workspace: currentWorkspace) {
            case .summon(let window):
                return summonAppWindow(window, to: currentWorkspace, io: io)
            case .openNewWindow:
                return try await openNewWindow(appName: installedApp.name, pids: managedPids, on: currentWorkspace, io: io)
            case .open:
                openApp(installedApp)
                return true
        }
    }

    /// Asks the running app for a new window through its menu bar, so the app's other windows stay on their
    /// workspaces. The window lands on the focused workspace when Airlock detects it.
    @MainActor
    private func openNewWindow(appName: String, pids: Set<pid_t>, on workspace: Workspace, io: CmdIo) async throws -> Bool {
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
    private func openApp(_ app: InstalledAppInfo) {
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
    /// Focus this window, moving it to the current workspace if it is elsewhere
    case summon(Window)
    /// Choose New Window from the app's menu bar
    case openNewWindow
    /// Launch the app, or activate it if it is running
    case open
}

/// `managedPids` are the app's processes whose windows Airlock manages. An app can be running without being among
/// them: it may still be launching, or it may not answer Accessibility requests because it hangs. So no managed
/// process doesn't mean the app isn't running, and `.open` must never start a second copy of it
@MainActor
func summonAppAction(managedPids: Set<pid_t>, newWindowIfAbsent: Bool, workspace: Workspace) -> SummonAppAction {
    guard !managedPids.isEmpty else { return .open }
    let appWindows = Workspace.all.flatMap { $0.allLeafWindowsRecursive.filter { managedPids.contains($0.app.pid) } }
    let windowOnWorkspace = appWindows.first { $0.nodeWorkspace == workspace }
    if newWindowIfAbsent && windowOnWorkspace == nil { return .openNewWindow }
    if let window = windowOnWorkspace ?? appWindows.first { return .summon(window) }
    return .open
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
