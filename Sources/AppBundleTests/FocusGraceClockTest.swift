@testable import AppBundle
import XCTest

@MainActor
final class FocusGraceClockTest: XCTestCase {
    func testGraceWindowsExpireIndependentlyAtTheirBoundaries() {
        var now = ContinuousClock().now
        let state = FocusStealingPreventionState(now: { now })
        XCTAssertFalse(state.isUserInitiatedFocusChange)
        XCTAssertFalse(state.hadRecentAppActivation)
        state.markUserInitiatedFocusChange()
        state.markRecentAppActivation()
        now = now.advanced(by: .milliseconds(499))
        XCTAssertTrue(state.isUserInitiatedFocusChange)
        XCTAssertTrue(state.hadRecentAppActivation)
        now = now.advanced(by: .milliseconds(1))
        XCTAssertTrue(state.isUserInitiatedFocusChange)
        XCTAssertFalse(state.hadRecentAppActivation)
        now = now.advanced(by: .milliseconds(500))
        XCTAssertFalse(state.isUserInitiatedFocusChange)
    }

    func testRepeatedUserActionExtendsGraceButAppActivationDoesNot() {
        var now = ContinuousClock().now
        let state = FocusStealingPreventionState(now: { now })
        state.markUserInitiatedFocusChange()
        now = now.advanced(by: .milliseconds(750))
        state.markUserInitiatedFocusChange()
        now = now.advanced(by: .milliseconds(999))
        XCTAssertTrue(state.isUserInitiatedFocusChange)
        state.markRecentAppActivation()
        now = now.advanced(by: .milliseconds(1))
        XCTAssertFalse(state.isUserInitiatedFocusChange)
        XCTAssertTrue(state.hadRecentAppActivation)
        state.reset()
        XCTAssertFalse(state.hadRecentAppActivation)
    }

    func testLaunchKeyPressLastsOneSecondAndIsSpentByAsking() {
        var now = ContinuousClock().now
        let state = FocusStealingPreventionState(now: { now })
        XCTAssertFalse(state.consumeLaunchKeyPress())
        state.markLaunchKeyPress()
        now = now.advanced(by: .milliseconds(999))
        XCTAssertFalse(state.isUserInitiatedFocusChange)
        XCTAssertTrue(state.consumeLaunchKeyPress())
        XCTAssertFalse(state.consumeLaunchKeyPress())
        state.markLaunchKeyPress()
        now = now.advanced(by: .seconds(1))
        XCTAssertFalse(state.consumeLaunchKeyPress())
        state.markLaunchKeyPress()
        state.reset()
        XCTAssertFalse(state.consumeLaunchKeyPress())
    }

    func testFocusSettlesForOneAppUntilItsDeadlineOrAClear() {
        var now = ContinuousClock().now
        let state = FocusStealingPreventionState(now: { now })
        XCTAssertFalse(state.isFocusSettling(appPid: 7))
        state.markFocusSettling(appPid: 7)
        XCTAssertFalse(state.isFocusSettling(appPid: 8))
        now = now.advanced(by: .milliseconds(749))
        XCTAssertTrue(state.isFocusSettling(appPid: 7))
        now = now.advanced(by: .milliseconds(1))
        XCTAssertFalse(state.isFocusSettling(appPid: 7))
        // Marking again, as a refused report does, starts the 750 ms over
        state.markFocusSettling(appPid: 7)
        now = now.advanced(by: .milliseconds(500))
        state.markFocusSettling(appPid: 7)
        now = now.advanced(by: .milliseconds(749))
        XCTAssertTrue(state.isFocusSettling(appPid: 7))
        state.clearFocusSettling()
        XCTAssertFalse(state.isFocusSettling(appPid: 7))
        state.markFocusSettling(appPid: 7)
        state.reset()
        XCTAssertFalse(state.isFocusSettling(appPid: 7))
    }
}
