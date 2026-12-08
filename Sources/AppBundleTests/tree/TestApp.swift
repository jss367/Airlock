@testable import AppBundle
import Common

final class TestApp: AbstractApp {
    let pid: Int32
    let rawAppBundleId: String?
    let name: String?
    let execPath: String? = nil
    let bundlePath: String? = nil
    @MainActor
    static let shared = TestApp(pid: 0, bundleId: "dev.airlock.test-app")
    /// A second app, for tests where it matters which app a window belongs to
    @MainActor
    static let other = TestApp(pid: 1, bundleId: "dev.airlock.other-test-app")
    @MainActor
    static var all: [TestApp] { [shared, other] }

    private init(pid: Int32, bundleId: String) {
        self.pid = pid
        self.rawAppBundleId = bundleId
        self.name = bundleId
    }

    var _windows: [Window] = []
    var windows: [Window] {
        get { _windows }
        set {
            if let focusedWindow {
                check(newValue.contains(focusedWindow))
            }
            _windows = newValue
        }
    }

    private var _focusedWindow: Window? = nil
    var focusedWindow: Window? {
        get { _focusedWindow }
        set {
            if let window = newValue {
                check(windows.contains(window))
            }
            _focusedWindow = newValue
        }
    }
    @MainActor func getFocusedWindow() -> Window? { _focusedWindow }
}
