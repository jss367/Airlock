import AppKit
import Common

final class MacWindow: Window {
    let macApp: MacApp
    @MainActor private var pendingDetection = WindowDetectionProgress()
    @MainActor private var detectionPrepared = false
    @MainActor private var completingDetection = false
    @MainActor private var detectionCallbacks: [WindowDetectedCallback]?
    private(set) var prevUnhiddenProportionalPositionInsideWorkspaceRect: CGPoint?

    @MainActor
    private init(_ id: UInt32, _ actor: MacApp, lastFloatingSize: CGSize?, parent: NonLeafTreeNodeObject, adaptiveWeight: CGFloat, index: Int) {
        self.macApp = actor
        super.init(id: id, actor, lastFloatingSize: lastFloatingSize, parent: parent, adaptiveWeight: adaptiveWeight, index: index)
    }

    @MainActor static var allWindowsMap: [UInt32: MacWindow] = [:]
    @MainActor static var allWindows: [MacWindow] { Array(allWindowsMap.values) }

    @MainActor
    @discardableResult
    static func getOrRegister(windowId: UInt32, macApp: MacApp, beforeRegistration: @MainActor () throws -> Void = {}, beforeDetectionCallbacks: @MainActor () async throws -> Void = {}, beforeWindowDetectionCallbacks: @MainActor (Window) async throws -> Void = { _ in }) async throws -> MacWindow {
        try beforeRegistration()
        if let existing = allWindowsMap[windowId] {
            try await existing.completePendingDetection(beforeCallbacks: beforeDetectionCallbacks, beforeWindowCallbacks: beforeWindowDetectionCallbacks)
            return existing
        }
        let rect = try await macApp.getAxRect(windowId)
        let data = try await unbindAndGetBindingDataForNewWindow(
            windowId,
            macApp,
            isStartupDetection(of: macApp) || !config.enableWindowManagement
                ? (rect?.center.monitorApproximation ?? mainMonitor).activeWorkspace
                : focus.workspace,
            window: nil,
        )

        // atomic synchronous section
        try beforeRegistration()
        if let existing = allWindowsMap[windowId] {
            try await existing.completePendingDetection(beforeCallbacks: beforeDetectionCallbacks, beforeWindowCallbacks: beforeWindowDetectionCallbacks)
            return existing
        }
        let window = MacWindow(windowId, macApp, lastFloatingSize: rect?.size, parent: data.parent, adaptiveWeight: data.adaptiveWeight, index: data.index)
        window.lastFloatingFrame = rect
        allWindowsMap[windowId] = window

        try await window.completePendingDetection(beforeCallbacks: beforeDetectionCallbacks, beforeWindowCallbacks: beforeWindowDetectionCallbacks)
        return window
    }

    @MainActor
    private func completePendingDetection(beforeCallbacks: @MainActor () async throws -> Void, beforeWindowCallbacks: @MainActor (Window) async throws -> Void) async throws {
        guard !pendingDetection.finished, !completingDetection else { return }
        completingDetection = true
        defer { completingDetection = false }
        if !detectionPrepared {
            try await debugWindowsIfRecording(self)
            var restored = false
            if config.enableWindowManagement {
                restored = try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: self)
                    || restoreSavedWorkspaceIfNeeded(newlyDetectedWindow: self)
            }
            detectionPrepared = true
            if restored { pendingDetection.finished = true; return }
        }
        // Preserve the rule list across cancellation/config reload so indices cannot replay rules.
        if detectionCallbacks == nil { detectionCallbacks = config.onWindowDetected }
        try await tryOnWindowDetected(self, beforeCallbacks: {
            try await beforeCallbacks()
            try await beforeWindowCallbacks(self)
        }, progress: pendingDetection, callbacks: detectionCallbacks)
        pendingDetection.finished = true
        detectionCallbacks = nil
        // At startup, a window an earlier Airlock process left in a corner. Later, an app reopening a window where
        // it last was, which can be the corner Airlock hid it in. Neither is marked hidden, so layout won't move it
        if nodeWorkspace?.isVisible == true {
            try await bringBackStrandedFloatingWindow(self)
        }
        if config.enableWindowManagement, let id = app.rawAppBundleId, let home = config.appWorkspaces[id],
           nodeWorkspace?.name != home, layoutReason == .standard, isFloating || parent is TilingContainer
        {
            _ = moveWindowToWorkspace(self, Workspace.get(byName: home), CmdIo(stdin: .emptyStdin), focusFollowsWindow: false, failIfNoop: false)
        }
        focusIfSummonedWindow(self)
    }

    // var description: String {
    //     let description = [
    //         ("title", title),
    //         ("role", axWindow.get(Ax.roleAttr)),
    //         ("subrole", axWindow.get(Ax.subroleAttr)),
    //         ("identifier", axWindow.get(Ax.identifierAttr)),
    //         ("modal", axWindow.get(Ax.modalAttr).map { String($0) } ?? ""),
    //         ("windowId", String(windowId)),
    //     ].map { "\($0.0): '\(String(describing: $0.1))'" }.joined(separator: ", ")
    //     return "Window(\(description))"
    // }

    func isWindowHeuristic(_ windowLevel: MacOsWindowLevel?) async throws -> Bool {
        try await macApp.isWindowHeuristic(windowId, windowLevel)
    }

    func isDialogHeuristic(_ windowLevel: MacOsWindowLevel?) async throws -> Bool {
        try await macApp.isDialogHeuristic(windowId, windowLevel)
    }

    func dumpAxInfo() async throws -> [String: Json] {
        try await macApp.dumpWindowAxInfo(windowId: windowId)
    }

    func setNativeFullscreen(_ value: Bool) {
        macApp.setNativeFullscreen(windowId, value)
    }

    func setNativeMinimized(_ value: Bool) {
        macApp.setNativeMinimized(windowId, value)
    }

    // skipClosedWindowsCache is an optimization when it's definitely not necessary to cache closed window.
    //                        If you are unsure, it's better to pass `false`
    @MainActor
    func garbageCollect(skipClosedWindowsCache: Bool) {
        if MacWindow.allWindowsMap.removeValue(forKey: windowId) == nil {
            return
        }
        if !skipClosedWindowsCache { cacheClosedWindowIfNeeded() }
        let parent = unbindFromParent().parent
        let deadWindowWorkspace = parent.nodeWorkspace
        let focus = focus
        if config.enableWindowManagement, let deadWindowWorkspace, closedWindowShouldMoveFocus(deadWindowWorkspace) {
            switch parent.cases {
                case .tilingContainer, .workspace, .macosHiddenAppsWindowsContainer, .macosFullscreenWindowsContainer:
                    let deadWindowFocus = deadWindowWorkspace.toLiveFocus()
                    _ = setFocus(to: deadWindowFocus)
                    // Guard against "Apple Reminders popup" bug: https://github.com/nikitabobko/AeroSpace/issues/201
                    if focus.windowOrNil?.app.pid != app.pid {
                        // Force focus to fix macOS annoyance with focused apps without windows.
                        //   https://github.com/nikitabobko/AeroSpace/issues/65
                        deadWindowFocus.windowOrNil?.nativeFocus()
                    }
                case .macosPopupWindowsContainer, .macosMinimizedWindowsContainer:
                    break // Don't switch back on popup destruction
            }
        }
    }

    @MainActor override var title: String { get async throws { try await macApp.getAxTitle(windowId) ?? "" } }
    @MainActor override var isMacosFullscreen: Bool { get async throws { try await macApp.isMacosNativeFullscreen(windowId) == true } }
    @MainActor override var isMacosMinimized: Bool { get async throws { try await macApp.isMacosNativeMinimized(windowId) == true } }
    @MainActor override var isMacosAppHidden: Bool { macApp.nsApp.isHidden }

    @MainActor
    override func unhideMacosApp() {
        // Request unhiding without treating the immediate return value as the final visibility state.
        // The session activates this app after moving its window into place.
        macApp.nsApp.unhide()
    }

    @MainActor
    override func nativeFocus(raise: Bool = false) {
        macApp.nativeFocus(windowId, raise: raise)
    }

    @MainActor
    func closeAxWindowConfirmed() async throws -> Bool {
        guard try await macApp.closeAndUnregisterAxWindowConfirmed(windowId) else { return false }
        garbageCollect(skipClosedWindowsCache: true)
        return true
    }

    override func closeAxWindow() {
        garbageCollect(skipClosedWindowsCache: true)
        macApp.closeAndUnregisterAxWindow(windowId)
    }

    @MainActor
    override func hideInCorner(_ corner: OptimalHideCorner, admissionCheck: @MainActor () async throws -> Void = {}) async throws {
        try await admissionCheck()
        guard let nodeMonitor else { return }
        // Don't accidentally override prevUnhiddenEmulationPosition in case of subsequent `hideInCorner` calls
        if !isHiddenInCorner {
            guard let windowRect = try await getAxRect() else { return }
            try await admissionCheck()
            // Check for isHiddenInCorner for the second time because of the suspension point above
            if !isHiddenInCorner {
                prevUnhiddenProportionalPositionInsideWorkspaceRect = proportionalPosition(windowRect)
            }
        }
        let p: CGPoint
        switch corner {
            case .bottomLeftCorner:
                let size = try await getAxSize()
                try await admissionCheck()
                guard let s = size else { fallthrough }
                // Zoom will jump off if you do one pixel offset https://github.com/nikitabobko/AeroSpace/issues/527
                let onePixelOffset = macApp.appId == .zoom ? .zero : CGPoint(x: 1, y: -1)
                p = nodeMonitor.visibleRect.bottomLeftCorner + onePixelOffset + CGPoint(x: -s.width, y: 0)
            case .bottomRightCorner:
                // Zoom will jump off if you do one pixel offset https://github.com/nikitabobko/AeroSpace/issues/527
                let onePixelOffset = macApp.appId == .zoom ? .zero : CGPoint(x: 1, y: 1)
                p = nodeMonitor.visibleRect.bottomRightCorner - onePixelOffset
        }
        try await admissionCheck()
        setAxFrame(p, nil)
    }

    @MainActor
    override func unhideFromCorner(restoreTilingPosition: Bool = false) {
        guard let prevUnhiddenProportionalPositionInsideWorkspaceRect else { return }
        guard let nodeWorkspace else { return } // hiding only makes sense for workspace windows
        guard let parent else { return }

        switch getChildParentRelation(child: self, parent: parent) {
            // Just a small optimization to avoid unnecessary AX calls for non floating windows
            // Tiling windows should be unhidden with layoutRecursive anyway
            case .floatingWindow:
                setAxFrame(unhiddenFloatingTopLeft(prevUnhiddenProportionalPositionInsideWorkspaceRect, nodeWorkspace), nil)
            case .tiling:
                if restoreTilingPosition {
                    let point = lastAppliedLayoutPhysicalRect?.topLeftCorner
                        ?? unhiddenFloatingTopLeft(prevUnhiddenProportionalPositionInsideWorkspaceRect, nodeWorkspace)
                    setAxFrame(point, nil)
                }
            case .macosNativeFullscreenWindow, .macosNativeHiddenAppWindow, .macosNativeMinimizedWindow,
                 .macosPopupWindow, .rootTilingContainer, .shimContainerRelation: break
        }

        self.prevUnhiddenProportionalPositionInsideWorkspaceRect = nil
    }

    @MainActor
    private func unhiddenFloatingTopLeft(_ proportionalPosition: CGPoint, _ workspace: Workspace) -> CGPoint {
        let workspaceRect = workspace.workspaceMonitor.rect
        var newX = workspaceRect.topLeftX + workspaceRect.width * proportionalPosition.x
        var newY = workspaceRect.topLeftY + workspaceRect.height * proportionalPosition.y
        // https://github.com/nikitabobko/AeroSpace/issues/1519
        let windowWidth = lastFloatingSize?.width ?? 0
        let windowHeight = lastFloatingSize?.height ?? 0
        newX = newX.coerce(in: workspaceRect.minX ... max(workspaceRect.minX, workspaceRect.maxX - windowWidth))
        newY = newY.coerce(in: workspaceRect.minY ... max(workspaceRect.minY, workspaceRect.maxY - windowHeight))
        return CGPoint(x: newX, y: newY)
    }

    /// Where the window will be once its workspace is shown again, or nil if it isn't hidden in the corner.
    /// Tiling windows go back to their last layout rect, floating windows to their saved position.
    @MainActor
    func rectWhenUnhidden(currentSize: CGSize) -> Rect? {
        guard let prevUnhiddenProportionalPositionInsideWorkspaceRect, let nodeWorkspace else { return nil }
        if let lastAppliedLayoutPhysicalRect { return lastAppliedLayoutPhysicalRect }
        let topLeft = unhiddenFloatingTopLeft(prevUnhiddenProportionalPositionInsideWorkspaceRect, nodeWorkspace)
        return Rect(topLeftX: topLeft.x, topLeftY: topLeft.y, width: currentSize.width, height: currentSize.height)
    }

    override var isHiddenInCorner: Bool {
        prevUnhiddenProportionalPositionInsideWorkspaceRect != nil
    }

    /// The top-left corner as a fraction of the monitor's width and height
    @MainActor
    private func proportionalPosition(_ windowRect: Rect) -> CGPoint {
        let monitorRect = windowRect.center.monitorApproximation.rect // Similar to layoutFloatingWindow. Non idempotent
        let absolutePoint = windowRect.topLeftCorner - monitorRect.topLeftCorner
        return CGPoint(x: absolutePoint.x / monitorRect.width, y: absolutePoint.y / monitorRect.height)
    }

    /// Where the window is, or will be once its workspace is shown again, as a fraction of its monitor's size
    @MainActor
    func unhiddenProportionalPositionBlocking(deadline: DispatchTime) -> CGPoint? {
        if let prevUnhiddenProportionalPositionInsideWorkspaceRect { return prevUnhiddenProportionalPositionInsideWorkspaceRect }
        guard DispatchTime.now() < deadline else { return nil }
        return macApp.getAxRectBlocking(windowId, deadline: deadline).map(proportionalPosition)
    }

    /// Treats the window as hidden at `position`. Layout then moves it there when its workspace is visible,
    /// or into the corner when it isn't
    @MainActor
    override func restoreUnhiddenProportionalPosition(_ position: CGPoint) {
        prevUnhiddenProportionalPositionInsideWorkspaceRect = position
    }

    override func getAxSize() async throws -> CGSize? {
        try await macApp.getAxSize(windowId)
    }

    override func setAxFrame(_ topLeft: CGPoint?, _ size: CGSize?) {
        macApp.setAxFrame(windowId, topLeft, size)
    }

    func setAxFrameBlocking(_ topLeft: CGPoint?, _ size: CGSize?) async throws {
        try await macApp.setAxFrameBlocking(windowId, topLeft, size)
    }

    override func getAxRect() async throws -> Rect? {
        try await macApp.getAxRect(windowId)
    }
}

extension Window {
    @MainActor
    func relayoutWindow(on workspace: Workspace, forceTile: Bool = false) async throws {
        let data = forceTile
            ? unbindAndGetBindingDataForNewTilingWindow(workspace, window: self)
            : try await unbindAndGetBindingDataForNewWindow(self.asMacWindow().windowId, self.asMacWindow().macApp, workspace, window: self)
        bind(to: data.parent, adaptiveWeight: data.adaptiveWeight, index: data.index)
    }
}

// The function is private because it's unsafe. It leaves the window in unbound state
@MainActor
private func unbindAndGetBindingDataForNewWindow(_ windowId: UInt32, _ macApp: MacApp, _ workspace: Workspace, window: Window?) async throws -> BindingData {
    let windowLevel = getWindowLevel(for: windowId)
    return switch try await macApp.getAxUiElementWindowType(windowId, windowLevel) {
        case .popup: BindingData(parent: macosPopupWindowsContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
        case .dialog: BindingData(parent: workspace, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
        case .window where config.tileNewWindows: unbindAndGetBindingDataForNewTilingWindow(workspace, window: window)
        case .window: BindingData(parent: workspace, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
    }
}

// The function is private because it's unsafe. It leaves the window in unbound state
@MainActor
private func unbindAndGetBindingDataForNewTilingWindow(_ workspace: Workspace, window: Window?) -> BindingData {
    window?.unbindFromParent() // It's important to unbind to get correct data from below
    let mruWindow = workspace.mostRecentWindowRecursive
    if let mruWindow, let tilingParent = mruWindow.parent as? TilingContainer {
        return BindingData(
            parent: tilingParent,
            adaptiveWeight: WEIGHT_AUTO,
            index: mruWindow.ownIndex.orDie() + 1,
        )
    } else {
        return BindingData(
            parent: workspace.rootTilingContainer,
            adaptiveWeight: WEIGHT_AUTO,
            index: INDEX_BIND_LAST,
        )
    }
}

@MainActor
func tryOnWindowDetected(_ window: Window, beforeCallbacks: @MainActor () async throws -> Void = {}, progress: WindowDetectionProgress = WindowDetectionProgress(), callbacks: [WindowDetectedCallback]? = nil) async throws {
    guard let parent = window.parent else { return }
    switch parent.cases {
        case .tilingContainer, .workspace, .macosMinimizedWindowsContainer,
             .macosFullscreenWindowsContainer, .macosHiddenAppsWindowsContainer:
            try await onWindowDetected(window, beforeCallbacks: beforeCallbacks, progress: progress, callbacks: callbacks ?? config.onWindowDetected)
        case .macosPopupWindowsContainer:
            break
    }
}

@MainActor
private func onWindowDetected(_ window: Window, beforeCallbacks: @MainActor () async throws -> Void, progress: WindowDetectionProgress, callbacks: [WindowDetectedCallback]) async throws {
    if !progress.eventBroadcast {
        progress.eventBroadcast = true
        broadcastEvent(.windowDetected(
            windowId: window.windowId,
            workspace: window.nodeWorkspace?.name,
            appBundleId: window.app.rawAppBundleId,
            appName: window.app.name,
        ))
    }
    guard config.enableWindowManagement else { return }
    try await progress.run(
        callbacks: callbacks,
        matches: { try await $0.matches(window) },
        beforeCallbacks: beforeCallbacks,
        checkFurther: { $0.checkFurtherCallbacks },
        command: { callback in
            let event: RefreshSessionEvent = isStartupDetection(of: window.app) ? .startup : .onWindowDetected
            _ = try await $refreshSessionEvent.withValue(event) {
                try await callback.run.runCmdSeq(.defaultEnv.copy(\.windowId, window.windowId), .emptyStdin)
            }
        },
    )
}

/// Whether a window of `app` found now is one that existed when Airlock started. An app that didn't answer during
/// the startup scan has its windows found later, by the session that follows its answer
func windowDetectionIsStartup(sessionIsStartup: Bool, appDeferredFromStartup: Bool) -> Bool {
    sessionIsStartup || appDeferredFromStartup
}

@MainActor
func isStartupDetection(of app: any AbstractApp) -> Bool {
    windowDetectionIsStartup(sessionIsStartup: isStartup, appDeferredFromStartup: MacApp.startupDeferredPids.contains(app.pid))
}

extension WindowDetectedCallback {
    @MainActor
    func matches(_ window: Window) async throws -> Bool {
        if let startupMatcher = matcher.duringAirlockStartup, startupMatcher != isStartupDetection(of: window.app) {
            return false
        }
        if let regex = matcher.windowTitleRegexSubstring, !(try await window.title).contains(regex) {
            return false
        }
        if let appId = matcher.appId, appId != window.app.rawAppBundleId {
            return false
        }
        if let regex = matcher.appNameRegexSubstring, !(window.app.name ?? "").contains(regex) {
            return false
        }
        if let workspace = matcher.workspace, workspace != window.nodeWorkspace?.name {
            return false
        }
        return true
    }
}

/// Check after metadata/title awaits and immediately before admitting configured commands.
/// Commands already admitted are not rolled back if focus changes while they run.
@MainActor
func runAdmittedWindowDetectionCallback(beforeCallbacks: @MainActor () async throws -> Void, onAdmission: @MainActor () -> Void = {}, run: @MainActor () async throws -> Void) async throws {
    try await beforeCallbacks()
    onAdmission()
    try await run()
}

/// A rejected admission remains pending on the cached model. Advance before running commands so
/// an admitted rule (even one that throws after changing windows) is never replayed on retry.
@MainActor
final class WindowDetectionProgress {
    var nextCallback = 0
    var eventBroadcast = false
    var finished = false
    private(set) var running = false

    func run<Callback>(callbacks: [Callback], matches: @MainActor (Callback) async throws -> Bool,
                       beforeCallbacks: @MainActor () async throws -> Void, checkFurther: @MainActor (Callback) -> Bool,
                       command: @MainActor (Callback) async throws -> Void) async throws
    {
        guard !finished, !running else { return }
        running = true
        defer { running = false }
        while nextCallback < callbacks.count {
            let callback = callbacks[nextCallback]
            guard try await matches(callback) else { nextCallback += 1; continue }
            try await runAdmittedWindowDetectionCallback(beforeCallbacks: beforeCallbacks, onAdmission: {
                self.nextCallback = checkFurther(callback) ? self.nextCallback + 1 : callbacks.count
            }, run: { try await command(callback) })
        }
        finished = true
    }
}
