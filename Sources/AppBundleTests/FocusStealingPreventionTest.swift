@testable import AppBundle
import AppKit
import Common
import XCTest

/// `prevent-focus-stealing` decides, for every focus change macOS reports, whether Airlock follows it
/// or pushes focus back. Each test starts with window 1 focused on workspace "focused", window 2 on
/// the same workspace, and window 3 on workspace "other", with macOS already reporting window 1.
/// Windows 1 and 2 belong to one app, and window 3 to another.
@MainActor
final class FocusStealingPreventionTest: XCTestCase {
    private var current: Window!
    private var sameWorkspace: Window!
    private var otherWorkspace: Window!

    override func setUp() async throws {
        setUpWorkspacesForTests()
        let focused = Workspace.get(byName: "focused").rootTilingContainer
        current = TestWindow.new(id: 1, parent: focused)
        sameWorkspace = TestWindow.new(id: 2, parent: focused)
        otherWorkspace = TestWindow.new(id: 3, parent: Workspace.get(byName: "other").rootTilingContainer, app: .other)
        check(current.focusWindow())
        _ = updateFocusCache(current)
    }

    func testDecisionForEachModeAndGraceWindow() {
        let rows: [(mode: PreventFocusStealingMode, grace: Bool, target: Window?, allowed: Bool)] = [
            (.off, false, sameWorkspace, true),
            (.off, false, otherWorkspace, true),
            (.crossWorkspace, false, current, true),
            (.crossWorkspace, false, sameWorkspace, true),
            (.crossWorkspace, false, otherWorkspace, false),
            (.crossWorkspace, true, otherWorkspace, true),
            (.crossWorkspace, false, nil, true),
            (.always, false, current, true),
            (.always, false, sameWorkspace, false),
            (.always, false, otherWorkspace, false),
            (.always, true, sameWorkspace, true),
            (.always, true, otherWorkspace, true),
            (.always, false, nil, true),
        ]
        for row in rows {
            config.preventFocusStealing = row.mode
            resetFocusStealingPreventionForTests()
            if row.grace { markUserInitiatedFocusChange(source: .hotkey) }
            assertEquals(
                shouldAllowFocusChange(to: row.target),
                row.allowed,
                additionalMsg: "mode: \(row.mode), grace: \(row.grace), target: \(row.target?.windowId.description ?? "nil")",
            )
        }
    }

    /// With nothing focused there is no window to protect, but `cross-workspace` still protects the
    /// workspace.
    func testDecisionFromAnEmptyWorkspace() {
        check(Workspace.get(byName: "empty").focusWorkspace())
        config.preventFocusStealing = .always
        assertTrue(shouldAllowFocusChange(to: otherWorkspace))
        config.preventFocusStealing = .crossWorkspace
        assertEquals(shouldAllowFocusChange(to: otherWorkspace), false)
    }

    /// An app activating itself is what `prevent-focus-stealing` exists to stop. The activation
    /// marker only tells space changes apart and must never count as the user asking for focus.
    func testAppActivationDoesNotOpenTheGraceWindow() {
        markRecentAppActivation()
        assertTrue(hadRecentAppActivation)
        assertEquals(isUserInitiatedFocusChange, false)
        assertEquals(shouldAllowFocusChange(to: otherWorkspace), false)
    }

    func testAllowedChangeIsAdopted() {
        assertTrue(updateFocusCache(sameWorkspace))
        assertTrue(focus.windowOrNil === sameWorkspace)
    }

    func testUnchangedNativeFocusIsNotASync() {
        config.preventFocusStealing = .always
        assertEquals(updateFocusCache(current), false)
        assertTrue(focus.windowOrNil === current)
    }

    func testCrossWorkspaceStealIsPushedBack() {
        assertEquals(updateFocusCache(otherWorkspace), false)
        assertTrue(focus.windowOrNil === current)
        assertEquals(focus.workspace.name, "focused")
        assertTrue(TestApp.shared.focusedWindow === current)
    }

    /// A shared workspace counts as part of the focused one, in both directions. The other
    /// workspaces stay protected, and so does everything in `always` mode.
    func testSharedWorkspaceIsNotAnotherWorkspace() {
        config.sharedWorkspaces = ["other"]
        let third = TestWindow.new(id: 4, parent: Workspace.get(byName: "third").rootTilingContainer)
        assertTrue(shouldAllowFocusChange(to: otherWorkspace))
        assertEquals(shouldAllowFocusChange(to: third), false)

        assertTrue(updateFocusCache(otherWorkspace))
        assertEquals(focus.workspace.name, "other")
        assertTrue(shouldAllowFocusChange(to: current))
        assertEquals(shouldAllowFocusChange(to: third), false)

        config.preventFocusStealing = .always
        assertEquals(shouldAllowFocusChange(to: current), false)
    }

    func testAlwaysModePushesBackASameWorkspaceSteal() {
        config.preventFocusStealing = .always
        assertEquals(updateFocusCache(sameWorkspace), false)
        assertTrue(focus.windowOrNil === current)
        assertTrue(TestApp.shared.focusedWindow === current)
    }

    /// Chrome activated with its last key window on a hidden workspace before reporting
    /// the window clicked on the right display. Even one layout pass would reveal the old window.
    func testClickOnSecondDisplayKeepsFirstDisplayOnItsWorkspace() async throws {
        let right = RightTestMonitor()
        defer { gcMonitors() }
        try await $additionalTestMonitors.withValue([right]) {
            config.multiMonitor.preventFocusStealing = .off
            config.focusWorkspaceOnMouseClick = false
            let center = focus.workspace
            let destination = Workspace.get(byName: "11")
            XCTAssertTrue(right.setActiveWorkspace(destination))
            let clicked = TestWindow.new(id: 4, parent: destination.rootTilingContainer, app: .other)
            let previous = try XCTUnwrap(otherWorkspace as? TestWindow)
            previous.remembersParkingForTests = true
            try await layoutWorkspaces()
            XCTAssertTrue(previous.isHiddenInCorner)

            let event = try XCTUnwrap(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero, mouseButton: .left))
            event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: 999)
            event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(clicked.windowId))
            GlobalObserver.recordLeftMouseDown(event)
            markRecentAppActivation()
            previous.nativeFocus()
            XCTAssertFalse(updateFocusCache(previous))
            try await layoutWorkspaces()
            XCTAssertTrue(previous.isHiddenInCorner)
            XCTAssertTrue(mainMonitor.activeWorkspace === center)
            XCTAssertTrue(focus.windowOrNil === current)
            XCTAssertTrue(TestApp.other.focusedWindow === previous)
            XCTAssertNil(TestApp.shared.focusedWindow)
            XCTAssertTrue(focusAttention.pending.isEmpty)

            markUserInitiatedFocusChange(source: .mouseUp)
            XCTAssertFalse(updateFocusCache(previous))
            clicked.nativeFocus()
            XCTAssertTrue(updateFocusCache(clicked))
            try await layoutWorkspaces()
            XCTAssertTrue(focus.windowOrNil === clicked)
            XCTAssertTrue(right.activeWorkspace === destination)
            XCTAssertTrue(mainMonitor.activeWorkspace === center)
            XCTAssertTrue(previous.isHiddenInCorner)
        }
    }

    func testNewActionEndsClickProtection() {
        let clicked = TestWindow.new(id: 4, parent: focus.workspace.rootTilingContainer, app: .other)
        for source: GraceSource in [.mouseDown, .hotkey, .cli] {
            markUserInitiatedFocusChange(source: .mouseDown, clickedWindow: clicked)
            XCTAssertFalse(updateFocusCache(otherWorkspace))
            markUserInitiatedFocusChange(source: source)
            XCTAssertTrue(updateFocusCache(otherWorkspace))
            XCTAssertTrue(updateFocusCache(current))
        }
    }

    func testClickDoesNotSuppressAnActivationFromADifferentApp() {
        markUserInitiatedFocusChange(source: .mouseDown, clickedWindow: sameWorkspace)
        XCTAssertTrue(updateFocusCache(otherWorkspace))
    }

    func testClickOnAnAlreadyActiveAppAllowsItsOwnWorkspaceChange() {
        markUserInitiatedFocusChange(source: .mouseDown, clickedWindow: current)
        XCTAssertTrue(updateFocusCache(sameAppWindowOnAHiddenWorkspace()))
    }

    func testClosingTheClickedWindowAllowsTheAppsNextWindow() {
        let clicked = TestWindow.new(id: 4, parent: focus.workspace.rootTilingContainer, app: .other)
        markUserInitiatedFocusChange(source: .mouseDown, clickedWindow: clicked)
        clicked.closeAxWindow()
        XCTAssertTrue(updateFocusCache(otherWorkspace))
    }

    func testExpiredClickDoesNotReviveOnMouseUp() {
        var now = ContinuousClock().now
        let state = FocusStealingPreventionState(now: { now })
        let clicked = TestWindow.new(id: 4, parent: focus.workspace.rootTilingContainer, app: .other)
        state.markUserInitiatedFocusChange(clickedWindow: clicked)
        XCTAssertTrue(state.pendingClickTarget(for: otherWorkspace) === clicked)
        now = now.advanced(by: .seconds(1))
        XCTAssertNil(state.pendingClickTarget(for: otherWorkspace))
        state.markUserInitiatedFocusChange(isMouseUp: true)
        XCTAssertNil(state.pendingClickTarget(for: otherWorkspace))
    }

    /// Window 1 just got focus, and its app reports its window on a hidden workspace instead. Following
    /// that is how Chrome made Airlock flip between workspaces several times a second.
    func testAppCantBounceFocusToItsWindowOnAHiddenWorkspace() {
        config.preventFocusStealing = .off
        let elsewhere = sameAppWindowOnAHiddenWorkspace()
        elsewhere.nativeFocus()
        assertEquals(updateFocusCache(elsewhere), false)
        assertTrue(focus.windowOrNil === current)
        assertEquals(focus.workspace.name, "focused")
        assertTrue(TestApp.shared.focusedWindow === current)
    }

    /// A hotkey opens the grace window and then moves focus itself. The app's answer arrives inside
    /// the grace window, and it is still the app's answer, not the user's.
    func testBounceAfterAHotkeyMovedFocusIsRefusedInsideTheGraceWindow() {
        markUserInitiatedFocusChange(source: .hotkey)
        check(sameWorkspace.focusWindow())
        let elsewhere = sameAppWindowOnAHiddenWorkspace()
        assertEquals(updateFocusCache(elsewhere), false)
        assertTrue(focus.windowOrNil === sameWorkspace)
        assertTrue(TestApp.shared.focusedWindow === sameWorkspace)
    }

    /// The user gets to the app's other window with a new action, such as a Dock click.
    func testUserActionAfterTheFocusMoveAdmitsTheAppsOtherWindow() {
        config.preventFocusStealing = .off
        let elsewhere = sameAppWindowOnAHiddenWorkspace()
        markUserInitiatedFocusChange(source: .mouseDown)
        assertTrue(updateFocusCache(elsewhere))
        assertEquals(focus.workspace.name, "third")
    }

    /// A click on a window moves focus between pressing and releasing the button, so the release
    /// can't count as a new action.
    func testMouseUpDoesNotAdmitTheAppsOtherWindow() {
        config.preventFocusStealing = .off
        let elsewhere = sameAppWindowOnAHiddenWorkspace()
        markUserInitiatedFocusChange(source: .mouseUp)
        assertEquals(updateFocusCache(elsewhere), false)
        assertEquals(focus.workspace.name, "focused")
    }

    /// The second half of the loop: Airlock followed the app to another workspace, and the app
    /// answers with the window it came from.
    func testAppCantBounceBackAfterAirlockFollowedIt() {
        config.preventFocusStealing = .off
        let elsewhere = sameAppWindowOnAHiddenWorkspace()
        markUserInitiatedFocusChange(source: .mouseDown)
        assertTrue(updateFocusCache(elsewhere))
        current.nativeFocus()
        assertEquals(updateFocusCache(current), false)
        assertEquals(focus.workspace.name, "third")
        assertTrue(TestApp.shared.focusedWindow === elsewhere)
    }

    /// A refused window is deferred like any blocked one, so the user can still go to it. `off` mode
    /// defers nothing, so this is the grace window of a mode that does.
    func testRefusedBounceIsRecordedForFocusAttention() {
        markUserInitiatedFocusChange(source: .hotkey)
        check(sameWorkspace.focusWindow())
        assertEquals(updateFocusCache(sameAppWindowOnAHiddenWorkspace()), false)
        assertEquals(focusAttention.pending.map(\.windowId), [4])
    }

    private func sameAppWindowOnAHiddenWorkspace() -> Window {
        TestWindow.new(id: 4, parent: Workspace.get(byName: "third").rootTilingContainer)
    }

    func testOffModeFollowsMacOs() {
        config.preventFocusStealing = .off
        assertTrue(updateFocusCache(otherWorkspace))
        assertTrue(focus.windowOrNil === otherWorkspace)
        assertEquals(focus.workspace.name, "other")
    }

    func testGraceWindowLetsTheUserCrossWorkspaces() {
        markUserInitiatedFocusChange(source: .hotkey)
        assertTrue(updateFocusCache(otherWorkspace))
        assertTrue(focus.windowOrNil === otherWorkspace)
        assertEquals(focus.workspace.name, "other")
    }

    /// An app that keeps grabbing focus gets pushed back every time, not only the first.
    func testRepeatedStealIsPushedBackEachTime() {
        assertEquals(updateFocusCache(otherWorkspace), false)
        otherWorkspace.nativeFocus()
        assertEquals(updateFocusCache(otherWorkspace), false)
        assertTrue(TestApp.shared.focusedWindow === current)
        assertTrue(focus.windowOrNil === current)
    }

    /// A blocked steal must not be remembered as the window macOS last focused. Otherwise, when the
    /// user then picks that window on purpose, the change looks like no change and Airlock never
    /// follows it.
    func testUserCanPickAWindowWhoseStealWasBlocked() {
        assertEquals(updateFocusCache(otherWorkspace), false)
        markUserInitiatedFocusChange(source: .hotkey)
        assertTrue(updateFocusCache(otherWorkspace))
        assertTrue(focus.windowOrNil === otherWorkspace)
    }

    /// At startup the window macOS reports focused is the user's, even when it sits on a workspace
    /// other than the one Airlock focused first.
    func testStartupAdoptsMacOsFocus() {
        $_isStartup.withValue(true) {
            assertTrue(updateFocusCache(otherWorkspace))
        }
        assertTrue(focus.windowOrNil === otherWorkspace)
        assertEquals(focus.workspace.name, "other")
    }

    /// cmd-h on the focused app hands focus to the next app. Pushing focus back to the hidden window
    /// would unhide it and make cmd-h do nothing, so a window that is still shown takes focus instead.
    func testCrossWorkspaceStealAfterHideRefocusesAShownWindow() {
        (current as! TestWindow).isMacosAppHiddenForTests = true
        assertEquals(updateFocusCache(otherWorkspace), false)
        assertTrue(focus.windowOrNil === sameWorkspace)
        assertEquals(focus.workspace.name, "focused")
        assertTrue(TestApp.shared.focusedWindow === sameWorkspace)
    }

    func testCrossWorkspaceStealAfterHidingTheLastShownWindowDoesNotRefocusIt() {
        (current as! TestWindow).isMacosAppHiddenForTests = true
        (sameWorkspace as! TestWindow).isMacosAppHiddenForTests = true
        otherWorkspace.nativeFocus()
        assertEquals(updateFocusCache(otherWorkspace), false)
        assertEquals(focus.workspace.name, "focused")
        assertTrue(appForTests === TestApp.other)
    }

    /// In `always` mode, the app macOS picks after cmd-h is followed when it's on the same workspace.
    func testAlwaysModeFollowsMacOsWithinTheWorkspaceAfterHide() {
        config.preventFocusStealing = .always
        (current as! TestWindow).isMacosAppHiddenForTests = true
        assertTrue(updateFocusCache(sameWorkspace))
        assertTrue(focus.windowOrNil === sameWorkspace)
    }

    /// With automatically-unhide-macos-hidden-apps, Airlock unhides the app anyway, so the steal is
    /// pushed back to the focused window as usual.
    func testAutomaticUnhideKeepsPushingBackToTheHiddenWindow() {
        config.automaticallyUnhideMacosHiddenApps = true
        (current as! TestWindow).isMacosAppHiddenForTests = true
        assertEquals(updateFocusCache(otherWorkspace), false)
        assertTrue(focus.windowOrNil === current)
        assertTrue(TestApp.shared.focusedWindow === current)
    }

    /// Activating an app from a launcher makes macOS focus the app's last key window, which can be on
    /// another workspace. When the app also has a window here, the activation lands on that one.
    func testStealByAnAppWithAWindowHereFocusesThatWindow() {
        let otherAppHere = TestWindow.new(id: 4, parent: Workspace.get(byName: "focused").rootTilingContainer, app: .other)
        otherWorkspace.nativeFocus()
        assertEquals(updateFocusCache(otherWorkspace), false)
        assertTrue(focus.windowOrNil === otherAppHere)
        assertEquals(focus.workspace.name, "focused")
        assertTrue(appForTests === TestApp.other)
        assertTrue(TestApp.other.focusedWindow === otherAppHere)
        // The window macOS picked still asked for focus
        assertEquals(focusAttention.pending.map(\.windowId), [otherWorkspace.windowId])
        // macOS then reports the redirected window, which is now an ordinary same-workspace change
        assertTrue(updateFocusCache(otherAppHere))
        assertTrue(focus.windowOrNil === otherAppHere)
    }

    /// Of the app's windows here, the one focused most recently takes the activation.
    func testRedirectPicksTheAppsMostRecentWindowHere() {
        let focused = Workspace.get(byName: "focused").rootTilingContainer
        let older = TestWindow.new(id: 4, parent: focused, app: .other)
        let newer = TestWindow.new(id: 5, parent: focused, app: .other)
        check(older.focusWindow())
        check(newer.focusWindow())
        check(current.focusWindow())
        _ = updateFocusCache(current)
        assertEquals(updateFocusCache(otherWorkspace), false)
        assertTrue(focus.windowOrNil === newer)
    }

    /// An app window on a shared workspace is within reach, so it takes the activation too.
    func testRedirectReachesASharedWorkspace() {
        config.sharedWorkspaces = ["shared"]
        let onShared = TestWindow.new(id: 4, parent: Workspace.get(byName: "shared").rootTilingContainer, app: .other)
        assertEquals(updateFocusCache(otherWorkspace), false)
        assertTrue(focus.windowOrNil === onShared)
    }

    /// A window of an app that macOS keeps hidden (cmd-h) can't take the activation.
    func testRedirectSkipsAHiddenWindow() {
        let hidden = TestWindow.new(id: 4, parent: Workspace.get(byName: "focused").rootTilingContainer, app: .other)
        hidden.isMacosAppHiddenForTests = true
        assertEquals(updateFocusCache(otherWorkspace), false)
        assertTrue(focus.windowOrNil === current)
        assertTrue(TestApp.shared.focusedWindow === current)
    }

    /// `always` blocks focus changes within the workspace too, so it never redirects.
    func testAlwaysModeDoesNotRedirect() {
        config.preventFocusStealing = .always
        _ = TestWindow.new(id: 4, parent: Workspace.get(byName: "focused").rootTilingContainer, app: .other)
        assertEquals(updateFocusCache(otherWorkspace), false)
        assertTrue(focus.windowOrNil === current)
        assertTrue(TestApp.shared.focusedWindow === current)
    }

    /// Starting an app from a launcher activates it a moment after Return. Its window on another
    /// workspace comes here, and the user stays on the workspace they launched from.
    func testLaunchKeyPullsTheActivatedWindowHere() {
        markLaunchKeyPress()
        otherWorkspace.nativeFocus()
        assertTrue(updateFocusCache(otherWorkspace))
        assertTrue(focus.windowOrNil === otherWorkspace)
        assertEquals(focus.workspace.name, "focused")
        assertEquals(otherWorkspace.nodeWorkspace?.name, "focused")
        assertEquals(otherWorkspace.isFloating, false)
        assertTrue(appForTests === TestApp.other)
        assertEquals(focusAttention.pending.map(\.windowId), [])
        // macOS reporting the same window again is no change
        assertEquals(updateFocusCache(otherWorkspace), false)
        assertTrue(focus.windowOrNil === otherWorkspace)
    }

    func testPulledFloatingWindowStaysFloating() {
        let floating = TestWindow.new(id: 4, parent: Workspace.get(byName: "other"), app: .other)
        markLaunchKeyPress()
        assertTrue(updateFocusCache(floating))
        assertEquals(floating.nodeWorkspace?.name, "focused")
        assertTrue(floating.isFloating)
    }

    /// One Return press starts one app. A second app that activates itself in the same second is
    /// still a steal.
    func testLaunchKeyServesOneActivation() {
        let third = TestWindow.new(id: 4, parent: Workspace.get(byName: "third").rootTilingContainer, app: .other)
        markLaunchKeyPress()
        assertTrue(updateFocusCache(otherWorkspace))
        assertEquals(updateFocusCache(third), false)
        assertTrue(focus.windowOrNil === otherWorkspace)
        assertEquals(third.nodeWorkspace?.name, "third")
        assertEquals(focusAttention.pending.map(\.windowId), [third.windowId])
    }

    /// The app already has a window here, so that one takes the activation and nothing moves.
    func testLaunchKeyPrefersTheAppsWindowHere() {
        let otherAppHere = TestWindow.new(id: 4, parent: Workspace.get(byName: "focused").rootTilingContainer, app: .other)
        markLaunchKeyPress()
        assertEquals(updateFocusCache(otherWorkspace), false)
        assertTrue(focus.windowOrNil === otherAppHere)
        assertEquals(otherWorkspace.nodeWorkspace?.name, "other")
        // The press was spent on this activation
        assertEquals(consumeLaunchKeyPress(), false)
    }

    /// A click or a hotkey says where the user wants to go, so focus follows the window as before.
    func testGraceWindowWinsOverLaunchKey() {
        markLaunchKeyPress()
        markUserInitiatedFocusChange(source: .hotkey)
        assertTrue(updateFocusCache(otherWorkspace))
        assertEquals(focus.workspace.name, "other")
        assertEquals(otherWorkspace.nodeWorkspace?.name, "other")
    }

    /// `always` blocks an app on the focused workspace too. A launched app comes forward in place.
    func testLaunchKeyAdmitsASameWorkspaceWindowInAlwaysMode() {
        config.preventFocusStealing = .always
        markLaunchKeyPress()
        assertTrue(updateFocusCache(sameWorkspace))
        assertTrue(focus.windowOrNil === sameWorkspace)
        assertEquals(sameWorkspace.nodeWorkspace?.name, "focused")
    }

    func testLaunchKeyPullsInAlwaysMode() {
        config.preventFocusStealing = .always
        markLaunchKeyPress()
        assertTrue(updateFocusCache(otherWorkspace))
        assertTrue(focus.windowOrNil === otherWorkspace)
        assertEquals(otherWorkspace.nodeWorkspace?.name, "focused")
    }

    /// With `off`, Airlock follows macOS to the window's workspace and moves nothing.
    func testLaunchKeyMovesNothingInOffMode() {
        config.preventFocusStealing = .off
        markLaunchKeyPress()
        assertTrue(updateFocusCache(otherWorkspace))
        assertEquals(focus.workspace.name, "other")
        assertEquals(otherWorkspace.nodeWorkspace?.name, "other")
    }

    func testOnlyAFreshReturnOrEnterIsALaunchKey() {
        assertTrue(isLaunchKeyPress(keyCode: 36, isRepeat: false))
        assertTrue(isLaunchKeyPress(keyCode: 76, isRepeat: false))
        assertEquals(isLaunchKeyPress(keyCode: 36, isRepeat: true), false)
        assertEquals(isLaunchKeyPress(keyCode: 49, isRepeat: false), false)
    }
}
