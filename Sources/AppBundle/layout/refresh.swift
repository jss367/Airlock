import AppKit
import Common

@MainActor
func scheduleRefreshSession(
    _ event: RefreshSessionEvent,
    optimisticallyPreLayoutWorkspaces: Bool = false,
) {
    focusEvents.schedule(event) {
        await withErrorReporting("Refreshing windows (\(event.trigger))") {
            try await runRefreshSessionBlocking(event, optimisticallyPreLayoutWorkspaces: optimisticallyPreLayoutWorkspaces)
        }
    }
}

@MainActor
func runRefreshSessionBlocking(
    _ event: RefreshSessionEvent,
    layoutWorkspaces shouldLayoutWorkspaces: Bool = true,
    optimisticallyPreLayoutWorkspaces: Bool = false,
) async throws {
    let state = signposter.beginInterval(#function, "event: \(event) axTaskLocalAppThreadToken: \(axTaskLocalAppThreadToken?.idForDebug)")
    defer { signposter.endInterval(#function, state) }
    if !sessionCoordinator.isEnabled { return }
    focusEvents.note(event)
    try await $refreshSessionEvent.withValue(event) {
        try await $_isStartup.withValue(event.isStartup) {
            let focusSyncedFromMacOs = try await focusEvents.syncFocus(
                consumingEvidence: true,
                query: queryNativeFocusForSession,
                apply: updateFocusCache,
            )

            if shouldLayoutWorkspaces && optimisticallyPreLayoutWorkspaces { try await layoutWorkspaces() }

            refreshModel(focusSyncedFromMacOs: focusSyncedFromMacOs)
            try await refresh()
            gcMonitors()

            updateTrayText()
            SecureInputPanel.shared.refresh()
            try await normalizeLayoutReason()
            if shouldLayoutWorkspaces { try await layoutWorkspaces() }
            // Everything above can move focus on its own: refresh() garbage-collects the focused
            // window and picks a replacement, gcMonitors() rearranges workspaces across monitors,
            // normalizeLayoutReason() binds a minimized window to a container with no workspace.
            // One check here reports all of it while this session is still the honest cause,
            // instead of leaving it for whichever session runs next to claim.
            refreshModel()
            FocusFlashController.shared.flushPendingFlash()
        }
    }
}

/// A summon must wait until layout has restored the window from the hiding corner.
/// Keep the request local to this session so a canceled command can't raise a window later.
@MainActor
final class SessionFocus {
    @TaskLocal static var current: SessionFocus?
    weak var windowToRaise: Window?
}

@MainActor
func runLightSession<T>(
    _ event: RefreshSessionEvent,
    _ admission: RunSessionGuard,
    syncFocusBeforeBody: Bool = true,
    beforeEffects: @MainActor @escaping () async throws -> Void = {},
    body: @MainActor () async throws -> T,
) async throws -> T {
    let state = signposter.beginInterval(#function, "event: \(event) axTaskLocalAppThreadToken: \(axTaskLocalAppThreadToken?.idForDebug)")
    defer { signposter.endInterval(#function, state) }
    let checkEffects: @MainActor () async throws -> Void = {
        try admission.validateAdmission()
        try await beforeEffects()
        try admission.validateAdmission()
    }
    try await checkEffects()
    focusEvents.cancelRefresh() // Give priority to runSession
    return try await CommandInvocationIntent.$order.withValue(admission.invocationOrder) {
        try await $refreshSessionEvent.withValue(event) {
            try await $_isStartup.withValue(event.isStartup) {
                let focusSyncedFromMacOs = syncFocusBeforeBody ? try await focusEvents.syncFocus(
                    consumingEvidence: false,
                    query: {
                        let native = try await queryNativeFocusForSession(admissionCheck: admission.validateAdmission, beforeEffects: checkEffects)
                        // Validate before syncFocus applies its answer or refreshModel can restore stale focus.
                        try await checkEffects()
                        return native
                    },
                    apply: updateFocusCache,
                ) : false
                try await checkEffects()
                let focusBefore = focus.windowOrNil

                if syncFocusBeforeBody { refreshModel(focusSyncedFromMacOs: focusSyncedFromMacOs) }
                let sessionFocus = SessionFocus()
                let result = try await SessionFocus.$current.withValue(sessionFocus) { try await body() }
                try await checkEffects()
                refreshModel()

                let focusAfter = focus.windowOrNil

                updateTrayText()
                SecureInputPanel.shared.refresh()
                try await layoutWorkspaces(admissionCheck: checkEffects)
                try await checkEffects()
                FocusFlashController.shared.flushPendingFlash()
                if let focusAfter, focusAfter === sessionFocus.windowToRaise {
                    // Layout can suspend. Don't steal focus back from a newer selection.
                    if focusAfter === focus.windowOrNil { focusAfter.nativeFocus(raise: true) }
                } else if focusBefore != focusAfter {
                    focusAfter?.nativeFocus()
                }
                scheduleRefreshSession(event)
                return result
            }
        }
    }
}

@MainActor
private func queryNativeFocusForSession() async throws -> Window? {
    try await queryNativeFocusForSession(admissionCheck: {})
}

@MainActor
private func queryNativeFocusForSession(admissionCheck: @MainActor () throws -> Void, beforeEffects: @MainActor () async throws -> Void = {}) async throws -> Window? {
    let nativeFocused = try await getNativeFocusedWindow()
    // Stop directly after the initial query, before unmanaged-model sync or focus application.
    try admissionCheck()
    try await beforeEffects()
    try admissionCheck()
    if let nativeFocused {
        if !config.enableWindowManagement {
            try await syncUnmanagedWindow(nativeFocused, admissionCheck: beforeEffects)
        }
        try await debugWindowsIfRecording(nativeFocused)
    }
    return nativeFocused
}

@MainActor
func refreshModel(focusSyncedFromMacOs: Bool = false) {
    Workspace.garbageCollectUnusedWorkspaces()
    checkOnFocusChangedCallbacks(focusSyncedFromMacOs: focusSyncedFromMacOs)
    normalizeContainers()
}

@MainActor
private func refresh() async throws {
    // Garbage collect terminated apps and windows before working with all windows
    let mapping = try await MacApp.refreshAllAndGetAliveWindowIds(frontmostAppBundleId: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    let aliveWindowIds = mapping.values.flatMap { $0 }.toSet()

    for window in MacWindow.allWindows {
        if !aliveWindowIds.contains(window.windowId) {
            window.garbageCollect(skipClosedWindowsCache: false)
        }
    }
    for (app, windowIds) in mapping {
        for windowId in windowIds {
            try await MacWindow.getOrRegister(windowId: windowId, macApp: app)
        }
        // The windows the app had at startup are registered now. Windows it opens later are new ones
        MacApp.startupDeferredPids.remove(app.pid)
    }

    try await focusPendingChromeWindow()

    // Garbage collect workspaces after apps, because workspaces contain apps.
    Workspace.garbageCollectUnusedWorkspaces()
}

func refreshObs(_: AXObserver, ax: AXUIElement, notif: CFString, _: UnsafeMutableRawPointer?) {
    let notif = notif as String
    var pid: pid_t = 0
    let hasPid = AXUIElementGetPid(ax, &pid) == .success
    // A destroyed element has no window to ask about
    let windowId = notif == kAXUIElementDestroyedNotification as String ? nil : ax.containingWindowId()
    Task { @MainActor in
        if !sessionCoordinator.isEnabled { return }
        logEvent(AxNotificationRecord(
            notification: notif,
            appBundleId: hasPid ? MacApp.allAppsMap[pid]?.rawAppBundleId : nil,
            pid: hasPid ? pid : nil,
            windowId: windowId,
        ))
        scheduleRefreshSession(.ax(notif))
    }
}

enum OptimalHideCorner {
    case bottomLeftCorner, bottomRightCorner
}

@MainActor
func layoutWorkspaces(admissionCheck: @MainActor @escaping () async throws -> Void = {}) async throws {
    try await admissionCheck()
    if !config.enableWindowManagement {
        for window in Workspace.all.flatMap(\.allLeafWindowsRecursive) {
            try await admissionCheck()
            window.unhideFromCorner(restoreTilingPosition: true)
            try await syncUnmanagedWindow(window, admissionCheck: admissionCheck)
        }
        return
    }
    if !sessionCoordinator.isEnabled {
        for workspace in Workspace.all {
            for window in workspace.allLeafWindowsRecursive {
                try await admissionCheck()
                if window.isHiddenInCorner {
                    window.unhideFromCorner()
                } else {
                    try await bringBackStrandedFloatingWindow(window, admissionCheck: admissionCheck)
                }
            }
            try await workspace.layoutWorkspace(admissionCheck: admissionCheck) // Unhide tiling windows from corner
        }
        return
    }
    let monitors = monitors
    var monitorToOptimalHideCorner: [CGPoint: OptimalHideCorner] = [:]
    for monitor in monitors {
        let xOff = monitor.width * 0.1
        let yOff = monitor.height * 0.1
        // brc = bottomRightCorner
        let brc1 = monitor.rect.bottomRightCorner + CGPoint(x: 2, y: -yOff)
        let brc2 = monitor.rect.bottomRightCorner + CGPoint(x: -xOff, y: 2)
        let brc3 = monitor.rect.bottomRightCorner + CGPoint(x: 2, y: 2)

        // blc = bottomLeftCorner
        let blc1 = monitor.rect.bottomLeftCorner + CGPoint(x: -2, y: -yOff)
        let blc2 = monitor.rect.bottomLeftCorner + CGPoint(x: xOff, y: 2)
        let blc3 = monitor.rect.bottomLeftCorner + CGPoint(x: -2, y: 2)

        func contains(_ monitor: Monitor, _ point: CGPoint) -> Int { monitor.rect.contains(point) ? 1 : 0 }
        let important = 10

        let corner: OptimalHideCorner =
            monitors.sumOfInt { contains($0, blc1) + contains($0, blc2) + important * contains($0, blc3) } <
            monitors.sumOfInt { contains($0, brc1) + contains($0, brc2) + important * contains($0, brc3) }
            ? .bottomLeftCorner
            : .bottomRightCorner
        monitorToOptimalHideCorner[monitor.rect.topLeftCorner] = corner
    }

    // to reduce flicker, first unhide visible workspaces, then hide invisible ones
    for monitor in monitors {
        let workspace = monitor.activeWorkspace
        // A cancelled pass still logs the windows it got to
        var unparked: [UInt32] = []
        defer { if !unparked.isEmpty { logEvent(WindowsParkedRecord.unparked(workspace: workspace.name, windowIds: unparked)) } }
        for window in workspace.allLeafWindowsRecursive {
            try await admissionCheck()
            let wasParked = window.isHiddenInCorner
            window.unhideFromCorner()
            if wasParked && !window.isHiddenInCorner { unparked.append(window.windowId) }
        }
        try await workspace.layoutWorkspace(admissionCheck: admissionCheck)
    }
    for workspace in Workspace.all where !workspace.isVisible {
        let corner = monitorToOptimalHideCorner[workspace.workspaceMonitor.rect.topLeftCorner] ?? .bottomRightCorner
        var parked: [UInt32] = []
        defer { if !parked.isEmpty { logEvent(WindowsParkedRecord.parked(workspace: workspace.name, windowIds: parked)) } }
        for window in workspace.allLeafWindowsRecursive {
            try await admissionCheck()
            let wasParked = window.isHiddenInCorner
            try await window.hideInCorner(corner, admissionCheck: admissionCheck)
            if !wasParked && window.isHiddenInCorner { parked.append(window.windowId) }
        }
    }
}

@MainActor
private func normalizeContainers() {
    // Can't do it only for visible workspace because most of the commands support --window-id and --workspace flags
    for workspace in Workspace.all {
        workspace.normalizeContainers()
    }
}
