import AppKit
import Common

/// The app's event coordinator owns refresh cancellation, pending evidence, and the native focus
/// cache together. Independent instances let tests exercise asynchronous ordering without globals.
@MainActor let focusEvents = FocusEventCoordinator()

@MainActor func resetFocusCacheForTests() { focusEvents.reset() }

/// A refresh session syncs focus from macOS before it runs anything, so the session's own trigger
/// would blame whatever woke Airlock up — including a query command that cannot move focus at all.
/// Say plainly that macOS moved the focus, and keep the session as the "noticed during" qualifier.
func focusChangeTrigger(sessionTrigger: String?, syncedFromMacOs: Bool) -> String? {
    guard syncedFromMacOs else { return sessionTrigger }
    return sessionTrigger.map { "macos-focus-sync via \($0)" } ?? "macos-focus-sync"
}

/// The data should flow (from nativeFocused to focused) and
///                      (from nativeFocused to lastKnownNativeFocusedWindowId)
/// Alternative names: takeFocusFromMacOs, syncFocusFromMacOs
/// Returns whether it took a focus change from macOS, which the caller passes to `refreshModel` so
/// the change is reported as macOS's rather than the session's. Deliberately a return value and not
/// stored state: an optimistic refresh can be cancelled between here and the report, and a stored
/// marker would survive the cancellation to mislabel whatever the next session reports.
@MainActor func updateFocusCache(_ nativeFocused: Window?) -> Bool {
    // Record this even when the change below gets blocked or a Raycast launch redirects it. macOS did
    // make the window key, and a stale value lets MacApp.nativeFocus take its activate-only shortcut,
    // which leaves a same-app stealer key
    if !(nativeFocused?.parent is MacosPopupWindowsContainer) {
        (nativeFocused?.app as? MacApp)?.lastNativeFocusedWindowId = nativeFocused?.windowId
    }
    if let handled = raycastAppLaunches.handleFocus(nativeFocused) { return handled }
    if nativeFocused?.parent is MacosPopupWindowsContainer {
        return false
    }
    if let nativeFocused, let clicked = pendingClickTarget(for: nativeFocused) {
        // Let the click finish. Restoring the old focus here would steal it from the user.
        logBlockedFocus(nativeFocused, reason: .pendingClick, previous: focus, clickedWindowId: clicked.windowId)
        return false
    }
    var syncedFromMacOs = false
    if nativeFocused?.windowId != focusEvents.lastKnownNativeFocusedWindowId {
        let isAllowed = shouldAllowFocusChange(to: nativeFocused)
        // Refuses only a change Airlock was about to follow: in `off` mode, or inside the grace
        // window of the other modes. What those modes block on their own stays an ordinary block.
        // A refused hop is recorded below like any block, so those modes still let the user go to it
        let isLoopHop = isAllowed && isWorkspaceLoopHop(to: nativeFocused)
        if isAllowed && !isLoopHop {
            syncedFromMacOs = true
            _ = nativeFocused?.focusWindow()
            focusEvents.lastKnownNativeFocusedWindowId = nativeFocused?.windowId
        } else {
            // Snapshot both sides before the fallback below can change focus
            let previous = focus
            var restoreAction = "none"
            var restoreTarget: Window? = nil
            // Queued ahead of the push back below, so it shows what the app made of its windows
            if isLoopHop, let nativeFocused { logAppWindowState(of: nativeFocused, cause: .workspaceLoop) }
            // Ask once per blocked change, so a Return press can't also pull a later, unrelated steal
            // A loop hop is the app's doing, so it must not spend the press either
            let launchedByUser = !isLoopHop && consumeLaunchKeyPress()
            let bundleId = nativeFocused?.app.rawAppBundleId
            let rule = bundleId.flatMap { config.appBehavior[$0] }
            let home = bundleId.flatMap { config.appWorkspaces[$0] }
            // A global Return press doesn't identify the app the user meant to launch.
            // Only explicit Airlock actions may visit a workspace or open a window or folder.
            let canPull = launchedByUser && home == nil && (rule == nil || rule == .bring)
            if !isLoopHop, let nativeFocused, let sameAppWindow = sameAppWindowWithinReach(of: nativeFocused) {
                // The app was activated, and macOS picked its window on another workspace. Give the
                // activation the app's window on this workspace instead
                _ = sameAppWindow.focusWindow()
                sameAppWindow.nativeFocus()
                (restoreAction, restoreTarget) = ("same-app-window", sameAppWindow)
            } else if let nativeFocused, canPull, nativeFocused.layoutReason == .standard {
                // The user started the app from a launcher, and its window is on another workspace.
                // Bring the window here, the way summon-app does, instead of pushing focus back
                let fromWorkspace = nativeFocused.nodeWorkspace
                if let fromWorkspace, !workspacesWithinReach(of: previous.workspace).contains(fromWorkspace) {
                    RecentActivity.shared.record(nativeFocused, from: fromWorkspace.name, current: previous.workspace.name, pulled: true)
                    rememberSummon(nativeFocused)
                    let target: NonLeafTreeNodeObject = nativeFocused.isFloating ? previous.workspace : previous.workspace.rootTilingContainer
                    nativeFocused.bind(to: target, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
                }
                _ = nativeFocused.focusWindow()
                focusEvents.lastKnownNativeFocusedWindowId = nativeFocused.windowId
                logEvent(WindowPulledRecord(
                    mode: config.activePreventFocusStealing.rawValue,
                    windowId: nativeFocused.windowId,
                    appBundleId: nativeFocused.app.rawAppBundleId,
                    fromWorkspace: fromWorkspace?.name,
                    toWorkspace: previous.workspace.name,
                ))
                return true
            } else if let currentWindow = focus.windowOrNil, !currentWindow.staysHiddenByMacos {
                // Refocus the previously focused window to resist the steal
                currentWindow.nativeFocus()
                (restoreAction, restoreTarget) = ("window", currentWindow)
            } else if let shownWindow = focus.workspace.mostRecentShownWindow {
                // Refocusing a window of a hidden app would unhide it and undo the user's cmd-h.
                // Stay on the workspace with a window that is still shown
                _ = shownWindow.focusWindow()
                shownWindow.nativeFocus()
                (restoreAction, restoreTarget) = ("recent-shown-window", shownWindow)
            } else if !isUnitTest && !serverArgs.isReadOnly {
                // The focused workspace has no shown window, so there is no window to hand key focus back to.
                // Take it ourselves: otherwise the stealer stays key and receives keystrokes
                // while Airlock believes an empty workspace is focused
                NSApp.activate(ignoringOtherApps: true)
                restoreAction = "airlock"
            }
            if let nativeFocused {
                logBlockedFocus(nativeFocused, reason: isLoopHop ? .workspaceLoop : .preventFocusStealing,
                                previous: previous, restoreAction: restoreAction, restoreTarget: restoreTarget)
            }
            // A run of reports stays refused until the app goes quiet
            if let nativeFocused, isLoopHop { extendFocusSettling(for: nativeFocused) }
            // Blocked, not dropped: the window keeps asking until the user goes to it
            if let nativeFocused {
                focusAttention.record(nativeFocused)
                if let workspace = nativeFocused.nodeWorkspace {
                    RecentActivity.shared.record(nativeFocused, from: workspace.name, current: previous.workspace.name, pulled: false)
                }
            }
            return false
        }
    }
    return syncedFromMacOs
}

@MainActor
private func logBlockedFocus(
    _ rejected: Window,
    reason: FocusBlockReason,
    previous: LiveFocus,
    restoreAction: String = "none",
    restoreTarget: Window? = nil,
    clickedWindowId: UInt32? = nil,
) {
    logEvent(FocusBlockedRecord(
        reason: reason,
        mode: config.activePreventFocusStealing.rawValue,
        trigger: refreshSessionEvent?.trigger,
        rejectedWindowId: rejected.windowId,
        rejectedAppBundleId: rejected.app.rawAppBundleId,
        rejectedWorkspace: rejected.nodeWorkspace?.name,
        previousWindowId: previous.windowOrNil?.windowId,
        previousAppBundleId: previous.windowOrNil?.app.rawAppBundleId,
        previousWorkspace: previous.workspace.name,
        restoreAction: restoreAction,
        restoreTargetWindowId: restoreTarget?.windowId,
        restoreTargetAppBundleId: restoreTarget?.app.rawAppBundleId,
        clickedWindowId: clickedWindowId,
    ))
}
