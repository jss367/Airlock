import AppKit
import Common
import Foundation

/// Owns the four independent windows that follow a user action, an app activation, or a focus move.
/// A monotonic clock keeps wall-clock adjustments from extending or truncating them; tests can
/// advance time without sleeping.
@MainActor
final class FocusStealingPreventionState {
    private let now: () -> ContinuousClock.Instant
    private var userInitiatedDeadline: ContinuousClock.Instant?
    private weak var clickedWindow: Window?
    private var appActivationDeadline: ContinuousClock.Instant?
    private var launchKeyDeadline: ContinuousClock.Instant?
    private var settlingApp: (pid: Int32, deadline: ContinuousClock.Instant)?

    init(now: @escaping () -> ContinuousClock.Instant = { ContinuousClock().now }) {
        self.now = now
    }

    func markUserInitiatedFocusChange(clickedWindow: Window? = nil, isMouseUp: Bool = false) {
        // Mouse-up belongs to the same click. A long drag must not revive an expired target.
        if !isMouseUp || !isUserInitiatedFocusChange { self.clickedWindow = clickedWindow }
        userInitiatedDeadline = now().advanced(by: .seconds(1))
    }

    /// On activation an app can still name its previous key window. Following that answer
    /// reveals its hidden workspace even if the next refresh immediately corrects focus on
    /// another monitor. Only wait when we know the click landed on this app's visible window.
    func pendingClickTarget(for reported: Window) -> Window? {
        guard isUserInitiatedFocusChange, let clicked = clickedWindow, clicked.app.pid == reported.app.pid else { return nil }
        guard reported.nodeWorkspace?.isVisible == false, reported.app.pid != focus.windowOrNil?.app.pid,
              clicked.nodeWorkspace?.isVisible == true, !clicked.isHiddenInCorner, !clicked.isMacosAppHidden
        else {
            clickedWindow = nil
            return nil
        }
        return clicked
    }

    func markRecentAppActivation() {
        appActivationDeadline = now().advanced(by: .milliseconds(500))
    }

    func markLaunchKeyPress() {
        launchKeyDeadline = now().advanced(by: .seconds(1))
    }

    /// Focus moved to a window of this app, or the app tried to move it again while it was settling.
    func markFocusSettling(appPid: Int32) {
        settlingApp = (appPid, now().advanced(by: .milliseconds(750)))
    }

    func clearFocusSettling() {
        settlingApp = nil
    }

    func isFocusSettling(appPid: Int32) -> Bool {
        settlingApp.map { $0.pid == appPid && now() < $0.deadline } ?? false
    }

    var isUserInitiatedFocusChange: Bool { userInitiatedDeadline.map { now() < $0 } ?? false }
    var hadRecentAppActivation: Bool { appActivationDeadline.map { now() < $0 } ?? false }

    /// Whether Return was pressed in the last second. One press serves one activation, so asking
    /// also ends the window.
    func consumeLaunchKeyPress() -> Bool {
        defer { launchKeyDeadline = nil }
        return launchKeyDeadline.map { now() < $0 } ?? false
    }

    func reset() {
        userInitiatedDeadline = nil
        clickedWindow = nil
        appActivationDeadline = nil
        launchKeyDeadline = nil
        settlingApp = nil
    }
}

@MainActor private let focusStealingPrevention = FocusStealingPreventionState()

/// Allow notifications caused by a user action to arrive before protecting focus again.
@MainActor func markUserInitiatedFocusChange(source: GraceSource, clickedWindow: Window? = nil) {
    raycastAppLaunches.reset()
    focusStealingPrevention.markUserInitiatedFocusChange(clickedWindow: clickedWindow, isMouseUp: source == .mouseUp)
    // A new user action admits the next change, even to a window `isWorkspaceLoopHop` would refuse.
    // Releasing the button is the end of the click that pressing it started, and a click on a window
    // moves focus between the two, so mouse-up must not undo that move's protection
    if source != .mouseUp { focusStealingPrevention.clearFocusSettling() }
    logEvent(GraceOpenedRecord(source: source))
}
@MainActor var isUserInitiatedFocusChange: Bool { focusStealingPrevention.isUserInitiatedFocusChange }

@MainActor func pendingClickTarget(for reported: Window) -> Window? {
    guard config.enableWindowManagement, !isStartup else { return nil }
    return focusStealingPrevention.pendingClickTarget(for: reported)
}

/// An app activation helps identify app-initiated space changes, but is not itself user intent.
@MainActor func markRecentAppActivation() { focusStealingPrevention.markRecentAppActivation() }
@MainActor var hadRecentAppActivation: Bool { focusStealingPrevention.hadRecentAppActivation }

/// Return is how a launcher (Spotlight, Raycast, Alfred) or a terminal command starts an app. Global
/// key monitors can't see which app got the key, so any Return press counts for one second. Unlike
/// the grace window it doesn't let focus leave the workspace: `updateFocusCache` moves the activated
/// window here instead.
@MainActor func markLaunchKeyPress(sourceAppBundleId: String? = nil, capture: String? = nil) {
    focusStealingPrevention.markLaunchKeyPress()
    logEvent(LaunchKeyPressedRecord(sourceAppBundleId: sourceAppBundleId, capture: capture))
}
@MainActor func consumeLaunchKeyPress() -> Bool { focusStealingPrevention.consumeLaunchKeyPress() }

/// Called for every focus move, whoever made it. For 750 ms, or until the next user action, the app
/// whose window got focus can't pull focus to one of its windows on a hidden workspace, see
/// `isWorkspaceLoopHop`.
@MainActor func noteFocusMoved(to window: Window?) {
    if let window {
        focusStealingPrevention.markFocusSettling(appPid: window.app.pid)
    } else {
        focusStealingPrevention.clearFocusSettling()
    }
}

/// Whether macOS reporting `newWindow` as focused is an app bouncing focus between its own windows
/// on different workspaces, which Airlock must not follow in any mode.
///
/// An app has one focused window. Right after focus moves to one of an app's windows, the app can
/// report another of its windows instead. Following that report switches workspaces, which parks
/// and unparks the app's windows, and the app answers with yet another window. Seen with Chrome
/// windows on five workspaces of one monitor: a click on one, and later a hotkey to another
/// workspace, each started about four workspace switches a second. With `prevent-focus-stealing`
/// off that ran until another app was activated. In the other modes it would run until the grace
/// window of the click or hotkey closed.
///
/// Only a window on a hidden workspace is refused, and only until the next user action. The user
/// can't click a parked window, so without a new action the report is the app's own.
@MainActor func isWorkspaceLoopHop(to newWindow: Window?) -> Bool {
    guard config.enableWindowManagement, !isStartup else { return false }
    guard let newWindow, let newWorkspace = newWindow.nodeWorkspace else { return false }
    guard focusStealingPrevention.isFocusSettling(appPid: newWindow.app.pid) else { return false }
    return !newWorkspace.isVisible && !workspacesWithinReach(of: focus.workspace).contains(newWorkspace)
}

/// A refused hop keeps the app settling, so a run of reports stays refused until the app goes quiet.
@MainActor func extendFocusSettling(for window: Window) {
    focusStealingPrevention.markFocusSettling(appPid: window.app.pid)
}

/// Return and keypad Enter. A held key repeats, and the repeats say nothing new about intent.
func isLaunchKeyPress(keyCode: UInt16, isRepeat: Bool) -> Bool {
    !isRepeat && (keyCode == 36 || keyCode == 76)
}

/// A forwarded observer copy must never identify the observer as the original recipient.
func launchKeySourceBundleId(targetBundleId: String?, frontmostBundleId: String?, observerBundleId: String) -> String? {
    if let targetBundleId, targetBundleId != observerBundleId { return targetBundleId }
    return frontmostBundleId == observerBundleId ? nil : frontmostBundleId
}

@MainActor func resetFocusStealingPreventionForTests() {
    raycastAppLaunches.reset()
    focusStealingPrevention.reset()
    focusAttention.reset()
}

/// Determines whether a focus change to `newWindow` should be blocked based on the
/// `prevent-focus-stealing` config setting.
///
/// Returns `true` if the focus change should be allowed, `false` if it should be blocked.
/// A blocked window is recorded in `focusAttention`, so the user can still get to it.
@MainActor
func shouldAllowFocusChange(to newWindow: Window?) -> Bool {
    guard config.enableWindowManagement else { return true }
    let mode = config.activePreventFocusStealing
    guard mode != .off else { return true }
    guard !isUserInitiatedFocusChange else { return true }
    // At startup, macOS's focus is where the user left it before Airlock ran. There is no Airlock
    // focus yet for anything to steal from
    guard !isStartup else { return true }
    guard let newWindow else { return true }

    let currentFocus = focus
    // cmd-h on the focused app makes macOS hand focus to the next app. On the same workspace that is
    // where focus belongs now. A change to another workspace is still blocked, but `updateFocusCache`
    // doesn't push it back to the hidden window
    if let currentWindow = currentFocus.windowOrNil, currentWindow.staysHiddenByMacos,
       newWindow.nodeWorkspace == currentFocus.workspace
    {
        return true
    }

    switch mode {
        case .off:
            return true
        case .crossWorkspace:
            // Block if the new window is on a different workspace. Shared workspaces count as
            // part of the focused one, the same way app switching treats them
            guard let newWorkspace = newWindow.nodeWorkspace else { return true }
            return workspacesWithinReach(of: currentFocus.workspace).contains(newWorkspace)
        case .always:
            // Block if the newly focused window differs from the current one at all
            guard let currentWindow = currentFocus.windowOrNil else { return true }
            return newWindow.windowId == currentWindow.windowId
    }
}

/// The window to focus in place of a blocked `cross-workspace` steal by `stealer`'s app.
///
/// Activating an app (from Raycast, Spotlight, or an app calling activate()) makes macOS focus the
/// app's last key window, wherever it is. When the app also has a window within reach of the
/// focused workspace, `cross-workspace` would allow focusing that one anyway, so the activation
/// lands there instead of being pushed back. `always` blocks every change, so it never redirects.
@MainActor
func sameAppWindowWithinReach(of stealer: Window) -> Window? {
    guard config.activePreventFocusStealing == .crossWorkspace else { return nil }
    return workspacesWithinReach(of: focus.workspace)
        .flatMap(\.allLeafWindowsRecursive)
        .filter { $0.app.pid == stealer.app.pid && $0.layoutReason == .standard && !$0.staysHiddenByMacos }
        .max(by: { $0.focusRecency < $1.focusRecency })
}

extension Window {
    /// The window's app is hidden by macOS (cmd-h), and Airlock isn't going to unhide it. Focusing the
    /// window would activate the app and undo the hide
    @MainActor var staysHiddenByMacos: Bool { !config.automaticallyUnhideMacosHiddenApps && isMacosAppHidden }
}

extension Workspace {
    /// The window to give focus back to when the focused one can't take it, because its app was hidden
    @MainActor var mostRecentShownWindow: Window? {
        allLeafWindowsRecursive
            .filter { $0.layoutReason == .standard && !$0.staysHiddenByMacos }
            .max(by: { $0.focusRecency < $1.focusRecency })
    }
}

/// Logs what `window`'s app says about its own windows, as an `app-window-state` line. Call it
/// before asking macOS to focus anything, so the line shows the app's state and not Airlock's answer.
@MainActor func logAppWindowState(of window: Window, cause: FocusBlockReason) {
    let app = window.app
    let (appBundleId, pid, rejectedWindowId) = (app.rawAppBundleId, app.pid, window.windowId)
    app.captureAxState { state in
        logEvent(AppWindowStateRecord(
            cause: cause,
            appBundleId: appBundleId,
            pid: pid,
            rejectedWindowId: rejectedWindowId,
            appIsActive: state.isActive,
            appIsHidden: state.isHidden,
            frontmostAppBundleId: state.frontmostAppBundleId,
            focusedWindowId: state.focusedWindowId,
            mainWindowId: state.mainWindowId,
            captureMs: state.captureMs,
            windows: state.windows.map { ax in
                let managed = Window.get(byId: ax.windowId)
                return AppWindowStateRecord.WindowState(
                    windowId: ax.windowId,
                    workspace: managed?.nodeWorkspace?.name,
                    parked: managed?.isHiddenInCorner,
                    subrole: ax.subrole,
                    x: ax.topLeft.flatMap { Int(exactly: $0.x.rounded()) },
                    y: ax.topLeft.flatMap { Int(exactly: $0.y.rounded()) },
                    width: ax.size.flatMap { Int(exactly: $0.width.rounded()) },
                    height: ax.size.flatMap { Int(exactly: $0.height.rounded()) },
                    isMain: ax.isMain,
                    isMinimized: ax.isMinimized,
                    isFullscreen: ax.isFullscreen,
                    isModal: ax.isModal,
                    sheetCount: ax.sheetCount,
                )
            },
        ))
    }
}
