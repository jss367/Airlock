@testable import AppBundle
import Common
import XCTest

@MainActor
final class RaycastAppLaunchesTest: XCTestCase {
    private var current: Window!
    private var elsewhere: Window!

    func testForwardedMonitorTargetDoesNotIdentifyAirlockAsTheRecipient() {
        XCTAssertEqual(launchKeySourceBundleId(targetBundleId: "dev.airlock", frontmostBundleId: "com.raycast.macos", observerBundleId: "dev.airlock"), "com.raycast.macos")
        XCTAssertEqual(launchKeySourceBundleId(targetBundleId: "com.raycast.macos", frontmostBundleId: "com.brave.Browser", observerBundleId: "dev.airlock"), "com.raycast.macos")
        XCTAssertNil(launchKeySourceBundleId(targetBundleId: "dev.airlock", frontmostBundleId: "dev.airlock", observerBundleId: "dev.airlock"))
        XCTAssertEqual(launchKeySourceBundleId(targetBundleId: nil, frontmostBundleId: "com.apple.Terminal", observerBundleId: "dev.airlock"), "com.apple.Terminal")
    }

    override func setUp() async throws {
        setUpWorkspacesForTests()
        config.raycastAppLaunches = true
        current = TestWindow.new(id: 1, parent: Workspace.get(byName: "here").rootTilingContainer)
        elsewhere = TestWindow.new(id: 2, parent: Workspace.get(byName: "shared"), app: .other)
        _ = current.focusWindow()
        _ = updateFocusCache(current)
    }

    override func tearDown() async throws {
        raycastAppLaunches.reset()
        sessionCoordinator.setEnabled(true)
        summonedWindowRequest = nil
    }

    func testRaycastBringsAnAppFromSharedWorkspaceEvenWithProtectionOff() {
        config.sharedWorkspaces = ["shared"]
        config.preventFocusStealing = .off
        markLaunchKeyPress()
        raycastAppLaunches.markReturn(sourceAppBundleId: "com.raycast.macos")
        XCTAssertTrue(updateFocusCache(elsewhere))
        XCTAssertEqual(focus.workspace.name, "here")
        XCTAssertEqual(elsewhere.nodeWorkspace?.name, "here")
        XCTAssertTrue(elsewhere.isFloating)
        XCTAssertFalse(consumeLaunchKeyPress())
    }

    func testLocalWindowWinsOverAWindowOnSharedWorkspace() {
        config.sharedWorkspaces = ["shared"]
        let local = TestWindow.new(id: 3, parent: current.nodeWorkspace!.rootTilingContainer, app: .other)
        raycastAppLaunches.markReturn(sourceAppBundleId: "com.raycast.macos")
        XCTAssertTrue(updateFocusCache(elsewhere))
        XCTAssertTrue(focus.windowOrNil === local)
        XCTAssertEqual(elsewhere.nodeWorkspace?.name, "shared")
        XCTAssertTrue(TestApp.other.focusedWindow === local)
    }

    func testBrowserOpensOneNewWindowAndHoldsOldWindowOutsideWorkspace() async {
        config.preventFocusStealing = .off
        config.sharedWorkspaces = ["shared"]
        let state = RaycastAppLaunches()
        defer { state.reset() }
        let opened = expectation(description: "New Window requested")
        var count = 0
        state.markReturn(sourceAppBundleId: "com.raycast.macos")
        XCTAssertEqual(state.handleFocus(elsewhere, isBrowser: { _ in true }, openWindow: { window, workspace in
            XCTAssertTrue(window === self.elsewhere)
            XCTAssertEqual(workspace.name, "here")
            count += 1
            opened.fulfill()
            return true
        }), false)
        XCTAssertEqual(state.handleFocus(elsewhere), false)
        XCTAssertEqual(focus.workspace.name, "here")
        await fulfillment(of: [opened], timeout: 2)
        XCTAssertEqual(count, 1)
        XCTAssertEqual(state.handleFocus(elsewhere), false)
        let newWindow = TestWindow.new(id: 3, parent: current.nodeWorkspace!.rootTilingContainer, app: .other)
        XCTAssertEqual(state.handleFocus(newWindow), true)
        XCTAssertTrue(focus.windowOrNil === newWindow)
        XCTAssertEqual(elsewhere.nodeWorkspace?.name, "shared")
    }

    func testBrowserWithLocalWindowDoesNotRequestAnotherWindow() {
        let local = TestWindow.new(id: 3, parent: current.nodeWorkspace!.rootTilingContainer, app: .other)
        let state = RaycastAppLaunches()
        state.markReturn(sourceAppBundleId: "com.raycast.macos")
        XCTAssertEqual(state.handleFocus(elsewhere, isBrowser: { _ in true }, openWindow: { _, _ in
            XCTFail("Already has a window here")
            return false
        }), true)
        XCTAssertTrue(focus.windowOrNil === local)
    }

    func testPauseBeforeQueuedBrowserActionDoesNotOpenAWindow() async {
        raycastAppLaunches.markReturn(sourceAppBundleId: "com.raycast.macos")
        var opened = false
        XCTAssertEqual(raycastAppLaunches.handleFocus(elsewhere, isBrowser: { _ in true }, openWindow: { _, _ in
            opened = true
            return true
        }), false)
        sessionCoordinator.setEnabled(false)
        await Task.yield()
        sessionCoordinator.setEnabled(true)
        await Task.yield()
        XCTAssertFalse(opened)
        XCTAssertNil(raycastAppLaunches.handleFocus(elsewhere))
    }

    func testBrowserWaitExpiresWithoutMovingItsOldWindow() {
        var now = ContinuousClock().now
        let state = RaycastAppLaunches(now: { now })
        defer { state.reset() }
        state.markReturn(sourceAppBundleId: "com.raycast.macos")
        XCTAssertEqual(state.handleFocus(elsewhere, isBrowser: { _ in true }, openWindow: { _, _ in true }), false)
        now = now.advanced(by: .seconds(5))
        XCTAssertNil(state.handleFocus(elsewhere))
        XCTAssertEqual(elsewhere.nodeWorkspace?.name, "shared")
    }

    func testPullKeepsTiling() {
        let tiled = TestWindow.new(id: 3, parent: Workspace.get(byName: "other").rootTilingContainer, app: .other)
        raycastAppLaunches.markReturn(sourceAppBundleId: "com.raycast.macos")
        XCTAssertTrue(updateFocusCache(tiled))
        XCTAssertFalse(tiled.isFloating)
        XCTAssertEqual(tiled.nodeWorkspace?.name, "here")
    }

    func testExplicitBringOverridesBrowserDefault() {
        config.appBehavior[TestApp.other.rawAppBundleId!] = .bring
        let state = RaycastAppLaunches()
        state.markReturn(sourceAppBundleId: "com.raycast.macos")
        XCTAssertEqual(state.handleFocus(elsewhere, isBrowser: { _ in true }), true)
        XCTAssertEqual(elsewhere.nodeWorkspace?.name, "here")
    }

    func testRestoreOriginalWindowDoesNotConsumeLaunchAndNextAppDoes() {
        let state = RaycastAppLaunches()
        state.markReturn(sourceAppBundleId: "com.raycast.macos")
        XCTAssertNil(state.handleFocus(nil))
        XCTAssertNil(state.handleFocus(current))
        XCTAssertEqual(state.handleFocus(elsewhere), true)
        let third = TestWindow.new(id: 3, parent: Workspace.get(byName: "third"), app: .other)
        XCTAssertNil(state.handleFocus(third))
    }

    func testOtherSourcesAndDisabledFeatureDoNotChangeNativeBehavior() {
        let state = RaycastAppLaunches()
        state.markReturn(sourceAppBundleId: "com.apple.Terminal")
        XCTAssertNil(state.handleFocus(elsewhere))
        config.raycastAppLaunches = false
        state.markReturn(sourceAppBundleId: "com.raycast.macos")
        XCTAssertNil(state.handleFocus(elsewhere))
        XCTAssertEqual(elsewhere.nodeWorkspace?.name, "shared")
    }

    func testPauseAndWindowManagementOffDiscardPendingLaunches() {
        raycastAppLaunches.markReturn(sourceAppBundleId: "com.raycast.macos")
        sessionCoordinator.setEnabled(false)
        sessionCoordinator.setEnabled(true)
        XCTAssertNil(raycastAppLaunches.handleFocus(elsewhere))
        raycastAppLaunches.markReturn(sourceAppBundleId: "com.raycast.macos")
        config.enableWindowManagement = false
        XCTAssertNil(raycastAppLaunches.handleFocus(elsewhere))
        config.enableWindowManagement = true
        XCTAssertNil(raycastAppLaunches.handleFocus(elsewhere))
    }

    func testWorkspaceChangeAndLaterUserActionCancelIntent() {
        raycastAppLaunches.markReturn(sourceAppBundleId: "com.raycast.macos")
        _ = Workspace.get(byName: "different").focusWorkspace()
        XCTAssertNil(raycastAppLaunches.handleFocus(elsewhere))
        raycastAppLaunches.markReturn(sourceAppBundleId: "com.raycast.macos")
        markUserInitiatedFocusChange(source: .mouseDown)
        XCTAssertNil(raycastAppLaunches.handleFocus(elsewhere))
    }

    func testExpirationAndExplicitAppPreferences() {
        var now = ContinuousClock().now
        let state = RaycastAppLaunches(now: { now })
        state.markReturn(sourceAppBundleId: "com.raycast.macos")
        now = now.advanced(by: .seconds(1))
        XCTAssertNil(state.handleFocus(elsewhere))
        config.appWorkspaces[TestApp.other.rawAppBundleId!] = "assigned"
        state.markReturn(sourceAppBundleId: "com.raycast.macos")
        XCTAssertNil(state.handleFocus(elsewhere))
        config.appWorkspaces = [:]
        config.appBehavior[TestApp.other.rawAppBundleId!] = .visit
        state.markReturn(sourceAppBundleId: "com.raycast.macos")
        XCTAssertEqual(state.handleFocus(elsewhere), true)
        XCTAssertEqual(focus.workspace.name, "shared")
    }

    func testBrowserDetectionAndConfigParsing() {
        XCTAssertTrue(declaresWebURLScheme(["CFBundleURLTypes": [["CFBundleURLSchemes": ["HTTPS"]]]]))
        XCTAssertFalse(declaresWebURLScheme(["CFBundleURLTypes": [["CFBundleURLSchemes": ["my-app"]]]]))
        XCTAssertFalse(declaresWebURLScheme([:]))
        let (parsed, errors) = parseConfig("raycast-app-launches = true")
        XCTAssertTrue(errors.isEmpty)
        XCTAssertTrue(parsed.raycastAppLaunches)
        XCTAssertFalse(defaultConfig.raycastAppLaunches)
    }
}
