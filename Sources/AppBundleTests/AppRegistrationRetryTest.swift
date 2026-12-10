@testable import AppBundle
import XCTest

final class AppRegistrationRetryTest: XCTestCase {
    func testFirstRetryComesQuicklyForALaunchingApp() {
        XCTAssertEqual(appRegistrationRetryDelay(after: nil), .milliseconds(100))
    }

    func testWaitsDoubleSoAHungAppCostsLittle() {
        XCTAssertEqual(appRegistrationRetryDelay(after: .milliseconds(100)), .milliseconds(200))
        XCTAssertEqual(appRegistrationRetryDelay(after: .seconds(8)), .seconds(16))
    }

    func testWaitsStopGrowingAtHalfAMinute() {
        XCTAssertEqual(appRegistrationRetryDelay(after: .seconds(16)), .seconds(30))
        XCTAssertEqual(appRegistrationRetryDelay(after: .seconds(30)), .seconds(30))
    }

    func testWindowsOfAnAppDeferredFromStartupAreStartupWindows() {
        XCTAssertTrue(windowDetectionIsStartup(sessionIsStartup: false, appDeferredFromStartup: true))
        XCTAssertTrue(windowDetectionIsStartup(sessionIsStartup: true, appDeferredFromStartup: false))
    }

    func testWindowsOfAnAppFirstUnansweredAfterStartupAreNew() {
        XCTAssertFalse(windowDetectionIsStartup(sessionIsStartup: false, appDeferredFromStartup: false))
    }
}

@MainActor final class StartupDeferredWindowDetectionTest: XCTestCase {
    override func setUp() async throws {
        setUpWorkspacesForTests()
    }

    override func tearDown() async throws {
        MacApp.startupDeferredPids = []
    }

    func testStartupCallbacksMatchWindowsOfAnAppDeferredFromStartup() async throws {
        let window = TestWindow.new(id: 1, parent: focus.workspace.rootTilingContainer)
        MacApp.startupDeferredPids.insert(window.app.pid)
        let duringStartup = WindowDetectedCallback(matcher: WindowDetectedCallbackMatcher(duringAirlockStartup: true))
        let notDuringStartup = WindowDetectedCallback(matcher: WindowDetectedCallbackMatcher(duringAirlockStartup: false))
        let matchesDuringStartup = try await duringStartup.matches(window)
        let matchesNotDuringStartup = try await notDuringStartup.matches(window)
        XCTAssertTrue(matchesDuringStartup)
        XCTAssertFalse(matchesNotDuringStartup)
    }

    func testStartupCallbacksDontMatchWindowsOfOtherApps() async throws {
        let window = TestWindow.new(id: 1, parent: focus.workspace.rootTilingContainer)
        let duringStartup = WindowDetectedCallback(matcher: WindowDetectedCallbackMatcher(duringAirlockStartup: true))
        let notDuringStartup = WindowDetectedCallback(matcher: WindowDetectedCallbackMatcher(duringAirlockStartup: false))
        let matchesDuringStartup = try await duringStartup.matches(window)
        let matchesNotDuringStartup = try await notDuringStartup.matches(window)
        XCTAssertFalse(matchesDuringStartup)
        XCTAssertTrue(matchesNotDuringStartup)
    }
}
