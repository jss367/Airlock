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
}
