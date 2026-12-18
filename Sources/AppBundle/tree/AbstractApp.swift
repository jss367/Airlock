import Common
import Foundation

protocol AbstractApp: AnyObject, Hashable, AeroAny {
    var pid: Int32 { get }
    var rawAppBundleId: String? { get }

    @MainActor func getFocusedWindow() async throws -> Window?
    var name: String? { get }
    var execPath: String? { get }
    var bundlePath: String? { get }

    /// Reads the app's own account of its windows and hands it to `completion` on the main actor.
    /// The read is queued before this returns, so it runs ahead of a focus request made afterwards
    /// and shows the app's state before Airlock changed it. Only for the event log.
    @MainActor func captureAxState(_ completion: @escaping @MainActor @Sendable (AxAppState) -> Void)
}

/// What an app's accessibility API said about itself and its windows at one moment
struct AxAppState: Sendable {
    var isActive: Bool
    var isHidden: Bool
    var frontmostAppBundleId: String?
    /// The windows the app itself names as focused and main. They can differ from each other, and
    /// from what Airlock believes
    var focusedWindowId: UInt32?
    var mainWindowId: UInt32?
    var windows: [AxWindowState]
    /// How long the app took to answer
    var captureMs: Int
}

struct AxWindowState: Sendable {
    var windowId: UInt32
    var subrole: String? = nil
    var topLeft: CGPoint? = nil
    var size: CGSize? = nil
    var isMain: Bool? = nil
    var isMinimized: Bool? = nil
    var isFullscreen: Bool? = nil
    var isModal: Bool? = nil
    var sheetCount: Int = 0
}

extension AbstractApp {
    @MainActor func captureAxState(_ completion: @escaping @MainActor @Sendable (AxAppState) -> Void) {}

    static func == (lhs: Self, rhs: Self) -> Bool {
        if lhs.pid == rhs.pid {
            check(lhs === rhs)
            return true
        } else {
            check(lhs !== rhs)
            return false
        }
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(pid)
    }
}

extension Window {
    var macAppUnsafe: MacApp { app as! MacApp }
}
