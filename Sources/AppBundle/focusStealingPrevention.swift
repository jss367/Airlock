import AppKit
import Common
import Foundation

/// Owns the three independent windows that follow a user action or an app activation. A monotonic
/// clock keeps wall-clock adjustments from extending or truncating them; tests can advance time
/// without sleeping.
@MainActor
final class FocusStealingPreventionState {
    private let now: () -> ContinuousClock.Instant
    private var userInitiatedDeadline: ContinuousClock.Instant?
    private var appActivationDeadline: ContinuousClock.Instant?
    private var launchKeyDeadline: ContinuousClock.Instant?

    init(now: @escaping () -> ContinuousClock.Instant = { ContinuousClock().now }) {
        self.now = now
    }

    func markUserInitiatedFocusChange() {
        userInitiatedDeadline = now().advanced(by: .seconds(1))
    }

    func markRecentAppActivation() {
        appActivationDeadline = now().advanced(by: .milliseconds(500))
    }

    func markLaunchKeyPress() {
        launchKeyDeadline = now().advanced(by: .seconds(1))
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
        appActivationDeadline = nil
        launchKeyDeadline = nil
    }
}

@MainActor private let focusStealingPrevention = FocusStealingPreventionState()

/// Allow notifications caused by a user action to arrive before protecting focus again.
@MainActor func markUserInitiatedFocusChange(source: GraceSource) {
    raycastAppLaunches.reset()
    focusStealingPrevention.markUserInitiatedFocusChange()
    logEvent(GraceOpenedRecord(source: source))
}
@MainActor var isUserInitiatedFocusChange: Bool { focusStealingPrevention.isUserInitiatedFocusChange }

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
