import AppKit
import Common

// Potential alternative implementation
// https://github.com/swiftlang/swift-evolution/blob/main/proposals/0392-custom-actor-executors.md
final class MacApp: AbstractApp {
    /*conforms*/ let pid: Int32
    /*conforms*/ let rawAppBundleId: String?
    let appId: KnownBundleId?
    let nsApp: NSRunningApplication
    private let axApp: ThreadGuardedValue<AXUIElement>
    private let appAxSubscriptions: ThreadGuardedValue<[AxSubscription]> // keep subscriptions in memory
    private let windows: ThreadGuardedValue<[UInt32: AxWindow]> = .init([:])
    private var windowsCount = 0
    var lastNativeFocusedWindowId: UInt32? = nil
    private var thread: Thread?
    private var setFrameJobs: [UInt32: RunLoopJob] = [:]
    @MainActor private static var focusJob: RunLoopJob? = nil

    /*conforms*/ var name: String? { nsApp.localizedName }
    /*conforms*/ var execPath: String? { nsApp.executableURL?.path }
    /*conforms*/ var bundlePath: String? { nsApp.bundleURL?.path }

    @MainActor static var allAppsMap: [pid_t: MacApp] = [:]
    @MainActor private static var wipPids: [pid_t: AwaitableOneTimeBroadcastLatch] = [:]
    /// Running apps that didn't answer the last attempt to subscribe to their window events, with the wait before
    /// the next attempt. Airlock doesn't manage their windows until they answer
    @MainActor private static var unansweredApps: [pid_t: Duration] = [:]
    /// Apps that missed the startup scan because they didn't answer. Their windows existed when Airlock started, so
    /// they are detected as startup windows once the app answers. See `isStartupDetection(of:)`
    @MainActor static var startupDeferredPids: Set<pid_t> = []

    private init(_ nsApp: NSRunningApplication, _ axApp: AXUIElement, _ axSubscriptions: [AxSubscription], _ thread: Thread) {
        self.nsApp = nsApp
        self.axApp = .init(axApp)
        self.pid = nsApp.processIdentifier
        self.rawAppBundleId = nsApp.bundleIdentifier
        self.appId = nsApp.bundleIdentifier.flatMap { KnownBundleId.init(rawValue: $0) }
        assert(!axSubscriptions.isEmpty)
        self.appAxSubscriptions = .init(axSubscriptions)
        self.thread = thread
    }

    @MainActor
    @discardableResult
    static func getOrRegister(_ nsApp: NSRunningApplication) async throws -> MacApp? {
        // Unit tests use AbstractApp/TestWindow fixtures. A real AX object cannot be
        // decoded by the mock accessibility layer, even when the host grants AX access.
        if isUnitTest { return nil }
        // Don't perceive any of the lock screen windows as real windows
        // Otherwise, false positive ax notifications might trigger that lead to gcWindows
        if nsApp.bundleIdentifier == lockScreenAppBundleId { return nil }
        let pid = nsApp.processIdentifier
        // AX requests crash if you send them to yourself
        if pid == myPid { return nil }

        while true {
            if let existing = allAppsMap[pid] { return existing }
            try checkCancellation()
            // The app didn't answer. Waiting for it here would hold up the windows of every other app
            if unansweredApps[pid] != nil { return nil }
            if let wip = wipPids[pid] {
                try await wip.await()
                continue
            }
            startRegistration(nsApp)
        }
    }

    /// Subscribes to the app's window events on a thread of its own. An app that is launching, hung, or suspended
    /// doesn't answer, so the result arrives in `allAppsMap` or `unansweredApps` and `wipPids` tells when
    @MainActor
    private static func startRegistration(_ nsApp: NSRunningApplication) {
        let pid = nsApp.processIdentifier
        let wip = AwaitableOneTimeBroadcastLatch()
        wipPids[pid] = wip
        // The result is handled outside of this session, so remember whether it was the startup one
        let duringStartup = isStartup

        let thread = Thread {
            $axTaskLocalAppThreadToken.withValue(AxAppThreadToken(pid: pid, idForDebug: nsApp.idForDebug)) {
                let axApp = AXUIElementCreateApplication(nsApp.processIdentifier)
                let handlers: HandlerToNotifKeyMapping = [
                    (refreshObs, [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification]),
                ]
                let job = RunLoopJob()
                let subscriptions: [AxSubscription]
                do {
                    subscriptions = try AxSubscription.bulkSubscribe(nsApp, axApp, job, handlers)
                } catch {
                    logAppError(error, operation: "Subscribing to app window events")
                    subscriptions = []
                }
                let isGood = !subscriptions.isEmpty
                let app = isGood ? MacApp(nsApp, axApp, subscriptions, Thread.current) : nil
                Task { @MainActor in
                    if let app {
                        allAppsMap[pid] = app
                        // Nobody waited for this app, so nothing else will look for its windows
                        if unansweredApps.removeValue(forKey: pid) != nil {
                            logEvent(AppAnsweredRecord(appBundleId: nsApp.bundleIdentifier, pid: pid))
                            scheduleRefreshSession(.appAnswered)
                        }
                    } else {
                        retryRegistrationLater(nsApp, duringStartup: duringStartup)
                    }
                    await wip.signalToAll()
                    wipPids[pid] = nil
                }
                if isGood {
                    CFRunLoopRun()
                }
            }
        }
        thread.name = "AxAppThread \(nsApp.idForDebug)"
        thread.start()
    }

    @MainActor
    private static func retryRegistrationLater(_ nsApp: NSRunningApplication, duringStartup: Bool) {
        let pid = nsApp.processIdentifier
        if unansweredApps[pid] == nil {
            logEvent(AppUnansweredRecord(appBundleId: nsApp.bundleIdentifier, pid: pid))
            if duringStartup { startupDeferredPids.insert(pid) }
        }
        let delay = appRegistrationRetryDelay(after: unansweredApps[pid])
        unansweredApps[pid] = delay
        Task { @MainActor in
            try? await Task.sleep(for: delay)
            if nsApp.isTerminated {
                unansweredApps[pid] = nil
                startupDeferredPids.remove(pid)
            } else if unansweredApps[pid] != nil, wipPids[pid] == nil {
                startRegistration(nsApp)
            }
        }
    }

    func closeAndUnregisterAxWindow(_ windowId: UInt32) {
        if serverArgs.isReadOnly { return }
        setFrameJobs.removeValue(forKey: windowId)?.cancel()
        _ = withWindowAsync(windowId) { [windows] window, job in
            guard let closeButton = window.get(Ax.closeButtonAttr) else { return }
            if AXUIElementPerformAction(closeButton.cast, kAXPressAction as CFString) == .success {
                windows.threadGuarded.removeValue(forKey: windowId)
            }
        }
    }

    /// Await the AX result so interactive callers can retain failed close targets.
    func closeAndUnregisterAxWindowConfirmed(_ windowId: UInt32) async throws -> Bool {
        if serverArgs.isReadOnly { return false }
        setFrameJobs.removeValue(forKey: windowId)?.cancel()
        return try await withWindow(windowId) { [windows] window, job in
            guard let closeButton = window.get(Ax.closeButtonAttr),
                  AXUIElementPerformAction(closeButton.cast, kAXPressAction as CFString) == .success
            else { return false }
            windows.threadGuarded.removeValue(forKey: windowId)
            return true
        } == true
    }

    func getAxSize(_ windowId: UInt32) async throws -> CGSize? {
        try await withWindow(windowId) { window, job in
            window.get(Ax.sizeAttr)
        }
    }

    func getFocusedWindow() async throws -> Window? {
        try await getFocusedWindow(expectedWindowId: nil, beforeRegistration: {})
    }

    /// Commit a selected snapshot only after populating the AX-window cache used by model metadata/callbacks.
    @MainActor
    func getFocusedWindow(expectedWindowId: UInt32?, beforeRegistration: @MainActor () throws -> Void, beforeDetectionCallbacks: @MainActor () async throws -> Void = {}, beforeWindowDetectionCallbacks: @MainActor (Window) async throws -> Void = { _ in }) async throws -> Window? {
        try await registerFocusedWindowWithAxCache(
            expectedWindowId: expectedWindowId,
            registerAxWindow: {
                try await self.thread?.runInLoop { [nsApp, axApp, windows] job in
                    guard let focused = axApp.threadGuarded.get(Ax.focusedWindowAttr),
                          expectedWindowId == nil || focused.windowId == expectedWindowId else { return nil }
                    return try windows.threadGuarded.getOrRegisterAxWindow(windowId: focused.windowId, focused.ax.cast, nsApp, job)?.windowId
                }
            },
            beforeModelRegistration: beforeRegistration,
            registerModelWindow: { id in
                try await MacWindow.getOrRegister(windowId: id, macApp: self, beforeRegistration: beforeRegistration, beforeDetectionCallbacks: beforeDetectionCallbacks, beforeWindowDetectionCallbacks: beforeWindowDetectionCallbacks)
            },
        )
    }

    @MainActor func nativeFocus(_ windowId: UInt32, raise: Bool) {
        if serverArgs.isReadOnly { return }
        MacApp.focusJob?.cancel()
        // Performance optimization. If possible avoid doing AX requests
        // (important for apps which are slow at responding even such basic AX requests. E.g. Godot)
        // Beware of the macOS bug: https://github.com/nikitabobko/AeroSpace/issues/101
        // Activating an app alone can leave its only window behind another app.
        let activateOnly = !raise && (!NSScreen.screensHaveSeparateSpaces || monitors.count == 1) &&
            (lastNativeFocusedWindowId == windowId || windowsCount == 1)
        logEvent(NativeFocusRequestedRecord(
            windowId: windowId,
            appBundleId: rawAppBundleId,
            action: activateOnly ? "activate-app" : "raise-window",
        ))
        if activateOnly {
            nsApp.activate(options: [])
        } else {
            MacApp.focusJob = withWindowAsync(windowId) { [nsApp] window, job in
                // Raise firstly to make sure that by the time we activate the app, the window would be already on top
                window.set(Ax.isMainAttr, true)
                AXUIElementPerformAction(window, kAXRaiseAction as CFString)
                nsApp.activate(options: [])
            }
        }
    }

    /*conforms*/ @MainActor func captureAxState(_ completion: @escaping @MainActor @Sendable (AxAppState) -> Void) {
        let isActive = nsApp.isActive
        let isHidden = nsApp.isHidden
        let frontmostAppBundleId = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        thread?.runInLoopAsync { [axApp] job in
            let start = ContinuousClock.now
            let app = axApp.threadGuarded
            // Read these first. They are what the app changes while it bounces between windows
            let focusedWindowId = app.get(Ax.focusedWindowAttr)?.windowId
            let mainWindowId = app.get(Ax.mainWindowAttr)?.windowId
            let windows = (app.get(Ax.windowsAttr) ?? []).map { id, window in
                AxWindowState(
                    windowId: id,
                    subrole: window.get(Ax.subroleAttr),
                    topLeft: window.get(Ax.topLeftCornerAttr),
                    size: window.get(Ax.sizeAttr),
                    isMain: window.get(Ax.isMainAttr),
                    isMinimized: window.get(Ax.minimizedAttr),
                    isFullscreen: window.get(Ax.isFullscreenAttr),
                    isModal: window.get(Ax.modalAttr),
                    sheetCount: axSheetCount(window),
                )
            }
            let state = AxAppState(
                isActive: isActive,
                isHidden: isHidden,
                frontmostAppBundleId: frontmostAppBundleId,
                focusedWindowId: focusedWindowId,
                mainWindowId: mainWindowId,
                windows: windows,
                captureMs: Int((ContinuousClock.now - start) / .milliseconds(1)),
            )
            Task { @MainActor in completion(state) }
        }
    }

    func setAxFrame(_ windowId: UInt32, _ topLeft: CGPoint?, _ size: CGSize?) {
        setFrameJobs.removeValue(forKey: windowId)?.cancel()
        setFrameJobs[windowId] = withWindowAsync(windowId) { [axApp] window, job in
            try disableAnimations(app: axApp.threadGuarded, job) {
                try setFrame(window, topLeft, size, job)
            }
        }
    }

    func setAxFrameBlocking(_ windowId: UInt32, _ topLeft: CGPoint?, _ size: CGSize?) async throws {
        setFrameJobs.removeValue(forKey: windowId)?.cancel()
        try await withWindow(windowId) { [axApp] window, job in
            try disableAnimations(app: axApp.threadGuarded, job) {
                try setFrame(window, topLeft, size, job)
            }
        }
    }

    /// Presses the first enabled item with this title in the app's menu bar menus (File, Shell, and so on).
    /// Returns false if the app has no such item or the press fails.
    func pressMenuBarItem(titled title: String) async throws -> Bool {
        try await thread?.runInLoop { [axApp] job in
            pressAxMenuBarItem(app: axApp.threadGuarded, titled: title)
        } ?? false
    }

    func getAxWindowsCount() async throws -> Int? {
        try await thread?.runInLoop { [axApp] job in
            axApp.threadGuarded.get(Ax.windowsAttr)?.count
        }
    }

    func getAxRect(_ windowId: UInt32) async throws -> Rect? {
        try await withWindow(windowId) { window, job in getRect(window) }
    }

    // Blocking variants of getAxRect and setAxFrameBlocking for termination on the main thread, where nothing can be
    // awaited. See TerminationHandler.beforeTerminationBlocking
    func getAxRectBlocking(_ windowId: UInt32, deadline: DispatchTime) -> Rect? {
        thread?.runInLoopBlocking(deadline: deadline) { [windows] job in
            windows.threadGuarded[windowId].flatMap { getRect($0.ax) }
        }
    }

    func setAxFrameBlocking(_ windowId: UInt32, _ topLeft: CGPoint?, _ size: CGSize?, deadline: DispatchTime) {
        setFrameJobs.removeValue(forKey: windowId)?.cancel()
        _ = thread?.runInLoopBlocking(deadline: deadline) { [windows, axApp] job in
            guard let window = windows.threadGuarded[windowId] else { return () }
            return try disableAnimations(app: axApp.threadGuarded, job) {
                try setFrame(window.ax, topLeft, size, job)
            }
        }
    }

    func isWindowHeuristic(_ windowId: UInt32, _ windowLevel: MacOsWindowLevel?) async throws -> Bool {
        return try await withWindow(windowId) { [nsApp, axApp, appId] window, job in
            window.isWindowHeuristic(axApp: axApp.threadGuarded, appId, nsApp.activationPolicy, windowLevel)
        } == true
    }

    func getAxUiElementWindowType(_ windowId: UInt32, _ windowLevel: MacOsWindowLevel?) async throws -> AxUiElementWindowType {
        return try await withWindow(windowId) { [nsApp, axApp, appId] window, job in
            window.getWindowType(axApp: axApp.threadGuarded, appId, nsApp.activationPolicy, windowLevel)
        } ?? .window
    }

    func isDialogHeuristic(_ windowId: UInt32, _ windowLevel: MacOsWindowLevel?) async throws -> Bool {
        try await withWindow(windowId) { [appId] window, job in
            window.isDialogHeuristic(appId, windowLevel)
        } == true
    }

    func setNativeFullscreen(_ windowId: UInt32, _ value: Bool) {
        setFrameJobs.removeValue(forKey: windowId)?.cancel()
        setFrameJobs[windowId] = withWindowAsync(windowId) { window, job in
            window.set(Ax.isFullscreenAttr, value)
        }
    }

    func setNativeMinimized(_ windowId: UInt32, _ value: Bool) {
        setFrameJobs.removeValue(forKey: windowId)?.cancel()
        setFrameJobs[windowId] = withWindowAsync(windowId) { window, job in
            window.set(Ax.minimizedAttr, value)
        }
    }

    func dumpWindowAxInfo(windowId: UInt32) async throws -> [String: Json] {
        try await withWindow(windowId) { window, job in
            dumpAxRecursive(window, .window)
        } ?? [:]
    }

    func dumpAppAxInfo() async throws -> [String: Json] {
        try await thread?.runInLoop { [axApp] job in
            dumpAxRecursive(axApp.threadGuarded, .app)
        } ?? [:]
    }

    func getAxTitle(_ windowId: UInt32) async throws -> String? {
        try await withWindow(windowId) { window, job in
            window.get(Ax.titleAttr)
        }
    }

    func isMacosNativeFullscreen(_ windowId: UInt32) async throws -> Bool? {
        try await withWindow(windowId) { window, job in
            window.get(Ax.isFullscreenAttr)
        }
    }

    func isMacosNativeMinimized(_ windowId: UInt32) async throws -> Bool? {
        try await withWindow(windowId) { window, job in
            window.get(Ax.minimizedAttr)
        }
    }

    @MainActor
    static func refreshAllAndGetAliveWindowIds(
        frontmostAppBundleId: String?,
        runningApplications: () -> [NSRunningApplication] = { NSWorkspace.shared.runningApplications },
    ) async throws -> [MacApp: [UInt32]] {
        // A light command schedules a full refresh too. Keep that refresh in the
        // fixture model instead of discovering the runner's Finder/windows.
        if isUnitTest { return [:] }
        for (_, app) in MacApp.allAppsMap { // gc dead apps
            try checkCancellation()
            if app.nsApp.isTerminated {
                await app.destroy()
            }
        }
        return try await withThrowingTaskGroup(of: (pid_t, [UInt32]).self, returning: [MacApp: [UInt32]].self) { group in
            func refreshTheApp(_ nsApp: NSRunningApplication) {
                group.addTask { @Sendable @MainActor in
                    guard let app = try await MacApp.getOrRegister(nsApp) else { return (nsApp.processIdentifier, []) }
                    return (nsApp.processIdentifier, try await app.refreshAndGetAliveWindowIds(frontmostAppBundleId: frontmostAppBundleId))
                }
            }
            // Register new apps
            for nsApp in runningApplications() {
                try checkCancellation()
                if nsApp.activationPolicy == .regular {
                    refreshTheApp(nsApp)
                }
            }
            for (_, app) in MacApp.allAppsMap {
                try checkCancellation()
                // "About this Mac" window, TouchID, and a lot of other utility windows
                // We don't monitor them actively as we do for regular apps, but if a window of one of those utility
                // apps got focused it will end up in allAppsMap
                if app.nsApp.activationPolicy != .regular {
                    refreshTheApp(app.nsApp)
                }
            }
            var result: [MacApp: [UInt32]] = [:]
            for try await (pid, windowIds) in group {
                if let app = MacApp.allAppsMap[pid] {
                    result[app] = windowIds
                }
            }
            return result
        }
    }

    private func refreshAndGetAliveWindowIds(frontmostAppBundleId: String?) async throws -> [UInt32] {
        if nsApp.isTerminated {
            await destroy()
            return []
        }
        guard let thread else { return [] }
        let (alive, dead) = try await thread.runInLoop { [nsApp, windows, axApp] (job) -> ([UInt32], [UInt32]) in
            var alive: [UInt32: AxWindow] = windows.threadGuarded
            var dead = [UInt32: AxWindow]()
            // Second line of defence against lock screen. See the first line of defence: closedWindowsCache
            // Second and third lines of defence are technically needed only to avoid potential flickering
            if frontmostAppBundleId != lockScreenAppBundleId {
                (alive, dead) = try alive.partition {
                    try job.checkCancellation()
                    return $0.value.ax.containingWindowId() != nil
                }
            }

            for (id, window) in axApp.threadGuarded.get(Ax.windowsAttr) ?? [] {
                try job.checkCancellation()
                try alive.getOrRegisterAxWindow(windowId: id, window, nsApp, job)
            }

            windows.threadGuarded = alive
            return (Array(alive.keys), Array(dead.keys))
        }
        windowsCount = alive.count
        for windowId in dead {
            setFrameJobs.removeValue(forKey: windowId)?.cancel()
        }
        return alive
    }

    private func destroy() async {
        _ = await Task { @MainActor [pid] in
            _ = MacApp.allAppsMap.removeValue(forKey: pid)
            MacApp.startupDeferredPids.remove(pid)
        }.result
        for (_, job) in setFrameJobs {
            job.cancel()
        }
        setFrameJobs = [:]
        thread?.runInLoopAsync { [windows, appAxSubscriptions, axApp] job in
            appAxSubscriptions.destroy() // Destroy AX objects in reverse order of their creation
            windows.destroy()
            axApp.destroy()
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
        thread = nil // Disallow all future job submissions
    }

    private func withWindow<T>(_ windowId: UInt32, _ body: @Sendable @escaping (AXUIElement, RunLoopJob) throws -> T?) async throws -> T? {
        try await thread?.runInLoop { [windows] job in
            guard let window = windows.threadGuarded[windowId] else { return nil }
            return try body(window.ax, job)
        }
    }

    private func withWindowAsync(_ windowId: UInt32, _ body: @Sendable @escaping (AXUIElement, RunLoopJob) throws -> ()) -> RunLoopJob {
        thread?.runInLoopAsync { [windows] job in
            guard let window = windows.threadGuarded[windowId] else { return }
            do {
                try body(window.ax, job)
            } catch {
                logAppError(error, operation: "Applying an asynchronous window operation")
            }
        } ?? .cancelled
    }
}

/// How long to wait before asking an app again, after an attempt that followed a wait of `previous` got no answer.
/// A launching app answers within a moment. A hung one may never answer, and each attempt costs a thread that blocks
/// until macOS gives up, so the waits double up to half a minute.
func appRegistrationRetryDelay(after previous: Duration?) -> Duration {
    guard let previous else { return .milliseconds(100) }
    return min(previous * 2, .seconds(30))
}

private final class AxWindow {
    let windowId: UInt32
    let ax: AXUIElement
    // periphery:ignore
    private let axSubscriptions: [AxSubscription] // keep subscriptions in memory

    private init(windowId: UInt32, _ ax: AXUIElement, _ axSubscriptions: [AxSubscription]) {
        self.windowId = windowId
        self.ax = ax
        assert(!axSubscriptions.isEmpty)
        self.axSubscriptions = axSubscriptions
    }

    static func new(windowId: UInt32, _ ax: AXUIElement, _ nsApp: NSRunningApplication, _ job: RunLoopJob) throws -> AxWindow? {
        let handlers: HandlerToNotifKeyMapping = [
            (refreshObs, [kAXUIElementDestroyedNotification, kAXWindowDeminiaturizedNotification, kAXWindowMiniaturizedNotification]),
            (movedObs, [kAXMovedNotification]),
            (resizedObs, [kAXResizedNotification]),
        ]
        let subscriptions = try AxSubscription.bulkSubscribe(nsApp, ax, job, handlers)
        return !subscriptions.isEmpty ? AxWindow(windowId: windowId, ax, subscriptions) : nil
    }
}

extension [UInt32: AxWindow] {
    @discardableResult
    fileprivate mutating func getOrRegisterAxWindow(windowId id: UInt32, _ axWindow: AXUIElement, _ nsApp: NSRunningApplication, _ job: RunLoopJob) throws -> AxWindow? {
        if let existing = self[id] { return existing }
        // Delay new window detection if mouse is down
        // It helps with apps that allow dragging their tabs out to create new windows
        // https://github.com/nikitabobko/AeroSpace/issues/1001
        if isLeftMouseButtonDown { return nil }

        if let window = try AxWindow.new(windowId: id, axWindow, nsApp, job) {
            self[id] = window
            return window
        } else {
            return nil
        }
    }
}

private func getRect(_ window: AXUIElement) -> Rect? {
    guard let topLeftCorner = window.get(Ax.topLeftCornerAttr) else { return nil }
    guard let size = window.get(Ax.sizeAttr) else { return nil }
    return Rect(topLeftX: topLeftCorner.x, topLeftY: topLeftCorner.y, width: size.width, height: size.height)
}

private func setFrame(_ window: AXUIElement, _ topLeft: CGPoint?, _ size: CGSize?, _ job: RunLoopJob) throws {
    // Set size and then the position. The order is important https://github.com/nikitabobko/AeroSpace/issues/143
    //                                                        https://github.com/nikitabobko/AeroSpace/issues/335
    if let size { window.set(Ax.sizeAttr, size) }
    try job.checkCancellation()
    if let topLeft { window.set(Ax.topLeftCornerAttr, topLeft) } else { return }
    try job.checkCancellation()
    if let size { window.set(Ax.sizeAttr, size) }
}

// Some undocumented magic
// References: https://github.com/koekeishiya/yabai/commit/3fe4c77b001e1a4f613c26f01ea68c0f09327f3a
//             https://github.com/rxhanson/Rectangle/pull/285
private func disableAnimations<T>(app: AXUIElement, _ job: RunLoopJob, _ body: () throws -> T) throws -> T {
    let wasEnabled = app.get(Ax.enhancedUserInterfaceAttr) == true
    if wasEnabled {
        app.set(Ax.enhancedUserInterfaceAttr, false)
    }
    defer {
        if wasEnabled {
            app.set(Ax.enhancedUserInterfaceAttr, true)
        }
    }
    try job.checkCancellation()
    return try body()
}

/// Cache registration precedes metadata reads and detection callbacks. Injected stages also allow safe tests.
@MainActor
func registerFocusedWindowWithAxCache(
    expectedWindowId: UInt32?,
    registerAxWindow: () async throws -> UInt32?,
    beforeModelRegistration: @MainActor () throws -> Void = {},
    registerModelWindow: (UInt32) async throws -> Window?,
) async throws -> Window? {
    guard let id = try await registerAxWindow(), expectedWindowId == nil || id == expectedWindowId else { return nil }
    try beforeModelRegistration()
    return try await registerModelWindow(id)
}
