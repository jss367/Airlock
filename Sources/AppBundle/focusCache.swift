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
    if nativeFocused?.parent is MacosPopupWindowsContainer {
        return false
    }
    // Record this even when the change below gets blocked. macOS did make the window key, and a stale
    // value lets MacApp.nativeFocus take its activate-only shortcut, which leaves a same-app stealer key
    (nativeFocused?.app as? MacApp)?.lastNativeFocusedWindowId = nativeFocused?.windowId
    var syncedFromMacOs = false
    if nativeFocused?.windowId != focusEvents.lastKnownNativeFocusedWindowId {
        if shouldAllowFocusChange(to: nativeFocused) {
            syncedFromMacOs = true
            _ = nativeFocused?.focusWindow()
            focusEvents.lastKnownNativeFocusedWindowId = nativeFocused?.windowId
        } else {
            // Snapshot both sides before the fallback below can change focus
            let previous = focus
            let previousWindow = previous.windowOrNil
            var restoreAction = "none"
            var restoreTarget: Window? = nil
            // Ask once per blocked change, so a Return press can't also pull a later, unrelated steal
            let launchedByUser = consumeLaunchKeyPress()
            let bundleId = nativeFocused?.app.rawAppBundleId
            let rule = bundleId.flatMap { config.appBehavior[$0] }
            let home = bundleId.flatMap { config.appWorkspaces[$0] }
            if let nativeFocused, launchedByUser, nativeFocused.layoutReason == .standard,
               (rule == .visit && home == nil) || home == nativeFocused.nodeWorkspace?.name && home != nil
            {
                focusEvents.lastKnownNativeFocusedWindowId = nativeFocused.windowId
                return nativeFocused.focusWindow()
            }
            if let nativeFocused, let sameAppWindow = sameAppWindowWithinReach(of: nativeFocused) {
                // The app was activated, and macOS picked its window on another workspace. Give the
                // activation the app's window on this workspace instead
                _ = sameAppWindow.focusWindow()
                sameAppWindow.nativeFocus()
                (restoreAction, restoreTarget) = ("same-app-window", sameAppWindow)
            } else if let nativeFocused, launchedByUser, nativeFocused.layoutReason == .standard, home == nil, rule != .newWindow, rule != .project {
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
                logEvent(FocusBlockedRecord(
                    mode: config.activePreventFocusStealing.rawValue,
                    trigger: refreshSessionEvent?.trigger,
                    rejectedWindowId: nativeFocused.windowId,
                    rejectedAppBundleId: nativeFocused.app.rawAppBundleId,
                    rejectedWorkspace: nativeFocused.nodeWorkspace?.name,
                    previousWindowId: previousWindow?.windowId,
                    previousAppBundleId: previousWindow?.app.rawAppBundleId,
                    previousWorkspace: previous.workspace.name,
                    restoreAction: restoreAction,
                    restoreTargetWindowId: restoreTarget?.windowId,
                    restoreTargetAppBundleId: restoreTarget?.app.rawAppBundleId,
                ))
            }
            if launchedByUser, rule == .newWindow || rule == .project, home == nil, restoreAction != "same-app-window",
               let nativeFocused, let token: RunSessionGuard = .isServerEnabled, !isUnitTest
            {
                let workspace = previous.workspace
                Task {
                    await withErrorReporting("Opening a new window", userMessage: "Airlock could not open a new window.") {
                        try await runLightSession(.appLauncher, token) {
                            guard focus.workspace === workspace, nativeFocused.isBound else { return }
                            if rule == .project, let folder = workspace.projectFolder, let path = nativeFocused.app.bundlePath {
                                _ = try await NSWorkspace.shared.open([folder], withApplicationAt: URL(filePath: path), configuration: .init())
                                return
                            }
                            let io = CmdIo(stdin: .emptyStdin)
                            if try await !SummonAppCommand.openNewWindow(appName: nativeFocused.app.name ?? "",
                                                                         pids: [nativeFocused.app.pid], on: workspace, io: io)
                            {
                                MessageModel.shared.message = Message(description: "Can't Open Window", body: io.stderr.joined(separator: "\n"))
                            }
                        }
                    }
                }
            }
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
