@testable import AppBundle
import AppKit

final class TestWindow: Window, CustomStringConvertible {
    var _rect: Rect?
    /// Runs during getAxRect, where a real AX query suspends and lets a refresh run
    var duringGetAxRect: (@MainActor () -> ())? = nil

    @MainActor
    private init(_ id: UInt32, _ app: TestApp, _ parent: NonLeafTreeNodeObject, _ adaptiveWeight: CGFloat, _ rect: Rect?) {
        _rect = rect
        super.init(id: id, app, lastFloatingSize: rect.map { CGSize(width: $0.width, height: $0.height) }, parent: parent, adaptiveWeight: adaptiveWeight, index: INDEX_BIND_LAST)
    }

    @discardableResult
    @MainActor
    static func new(id: UInt32, parent: NonLeafTreeNodeObject, adaptiveWeight: CGFloat = 1, rect: Rect? = nil, app: TestApp = .shared) -> TestWindow {
        let wi = TestWindow(id, app, parent, adaptiveWeight, rect)
        app._windows.append(wi)
        return wi
    }

    var sizeQueryForTests: (@MainActor () async throws -> CGSize?)?

    nonisolated var description: String { "TestWindow(\(windowId))" }

    private(set) var raiseCount = 0

    @MainActor
    override func nativeFocus(raise: Bool = false) {
        if raise { raiseCount += 1 }
        let app = app as! TestApp
        appForTests = app
        app.focusedWindow = self
    }

    override func closeAxWindow() {
        unbindFromParent()
    }

    var testTitle: String?
    override var title: String {
        get async {
            testTitle ?? description
        }
    }

    @MainActor override func getAxRect() async throws -> Rect? {
        duringGetAxRect?()
        return _rect
    }

    override func getAxSize() async throws -> CGSize? {
        if let query = sizeQueryForTests { return try await query() }
        return _rect.map { CGSize(width: $0.width, height: $0.height) }
    }

    override func setAxFrame(_ topLeft: CGPoint?, _ size: CGSize?) {
        if let topLeft, let size {
            _rect = Rect(topLeftX: topLeft.x, topLeftY: topLeft.y, width: size.width, height: size.height)
        } else if let topLeft {
            _rect = Rect(topLeftX: topLeft.x, topLeftY: topLeft.y, width: _rect?.width ?? 0, height: _rect?.height ?? 0)
        } else if let size {
            _rect = Rect(topLeftX: _rect?.topLeftX ?? 0, topLeftY: _rect?.topLeftY ?? 0, width: size.width, height: size.height)
        }
    }

    /// Opt in to remember being parked, the way a real window does. Off by default, because most
    /// tests lay windows out without caring where the hidden ones went
    var remembersParkingForTests = false
    private var isParkedForTests = false
    override var isHiddenInCorner: Bool { isParkedForTests }

    @MainActor
    override func hideInCorner(_ corner: OptimalHideCorner, admissionCheck: @MainActor () async throws -> Void = {}) async throws {
        if remembersParkingForTests { isParkedForTests = true }
    }

    @MainActor
    override func unhideFromCorner(restoreTilingPosition: Bool = false) {
        isParkedForTests = false
    }

    var isMacosFullscreenForTests = false
    @MainActor override var isMacosFullscreen: Bool { get async throws { isMacosFullscreenForTests } }

    var isMacosMinimizedForTests = false
    @MainActor override var isMacosMinimized: Bool { get async throws { isMacosMinimizedForTests } }

    @MainActor override func unhideMacosApp() {
        isMacosAppHiddenForTests = false
    }

    var isMacosAppHiddenForTests = false
    @MainActor override var isMacosAppHidden: Bool { isMacosAppHiddenForTests }
}
