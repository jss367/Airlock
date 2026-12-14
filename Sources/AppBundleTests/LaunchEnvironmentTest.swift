@testable import AppBundle
import XCTest

@MainActor
final class LaunchEnvironmentTest: XCTestCase {
    func testStartupClearsNodeModeForElectronApps() {
        let key = "ELECTRON_RUN_AS_NODE"
        let original = ProcessInfo.processInfo.environment[key]
        defer {
            if let original {
                setenv(key, original, 1)
            } else {
                unsetenv(key)
            }
        }
        XCTAssertEqual(setenv(key, "1", 1), 0)
        let path = ProcessInfo.processInfo.environment["PATH"]

        clearInheritedElectronMode()

        XCTAssertNil(ProcessInfo.processInfo.environment[key])
        XCTAssertEqual(ProcessInfo.processInfo.environment["PATH"], path)
    }
}
