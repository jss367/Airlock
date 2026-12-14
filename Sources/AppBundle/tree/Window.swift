import AppKit
import Common

open class Window: TreeNode, Hashable {
    let windowId: UInt32
    let app: any AbstractApp
    var lastFloatingSize: CGSize?
    var lastFloatingFrame: Rect?
    @MainActor var summonOrigin: WindowPlacement?
    var isFullscreen: Bool = false
    var noOuterGapsInFullscreen: Bool = false
    var floatingFullscreenRestore: FloatingFullscreenRestore?
    var layoutReason: LayoutReason = .standard
    /// See: ``parentKindOutsideMacosState``
    var parentKindBeforeMacosNativeCommand: NonLeafTreeNodeKind? = nil
    /// When this window last gained focus, as a `focusRecencyCounter` value. 0 if never focused
    var focusRecency: UInt64 = 0

    @MainActor
    init(id: UInt32, _ app: any AbstractApp, lastFloatingSize: CGSize?, parent: NonLeafTreeNodeObject, adaptiveWeight: CGFloat, index: Int) {
        self.windowId = id
        self.app = app
        self.lastFloatingSize = lastFloatingSize
        super.init(parent: parent, adaptiveWeight: adaptiveWeight, index: index)
    }

    @MainActor static func get(byId windowId: UInt32) -> Window? {
        isUnitTest
            ? Workspace.all.flatMap { $0.allLeafWindowsRecursive }.first(where: { $0.windowId == windowId })
            : MacWindow.allWindowsMap[windowId]
    }

    @MainActor
    func closeAxWindow() { die("Not implemented") }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(windowId)
    }

    func getAxSize() async throws -> CGSize? { die("Not implemented") }
    var title: String { get async throws { die("Not implemented") } }
    var isMacosFullscreen: Bool { get async throws { false } }
    var isMacosMinimized: Bool { get async throws { false } }
    var isHiddenInCorner: Bool { die("Not implemented") }
    /// Whether the window's app is hidden by macOS (cmd-h)
    @MainActor var isMacosAppHidden: Bool { false }
    @MainActor
    func nativeFocus() { die("Not implemented") }
    @MainActor
    func unhideMacosApp() -> Bool { !isMacosAppHidden }
    func getAxRect() async throws -> Rect? { die("Not implemented") }
    func getCenter() async throws -> CGPoint? { try await getAxRect()?.center }

    @MainActor
    func hideInCorner(_ corner: OptimalHideCorner, admissionCheck: @MainActor () async throws -> Void = {}) async throws {}
    @MainActor
    func unhideFromCorner(restoreTilingPosition: Bool = false) {}
    @MainActor
    func restoreUnhiddenProportionalPosition(_ position: CGPoint) {}

    func setAxFrame(_ topLeft: CGPoint?, _ size: CGSize?) { die("Not implemented") }
}

enum LayoutReason: Equatable {
    case standard
    /// Reason for the cur temp layout is macOS native fullscreen, minimize, or hide
    case macos(prevParentKind: NonLeafTreeNodeKind)
}

extension Window {
    var isFloating: Bool { parent is Workspace }

    func clearFullscreen() {
        isFullscreen = false
        floatingFullscreenRestore = nil
    }

    @discardableResult
    @MainActor
    func bindAsFloatingWindow(to workspace: Workspace) -> BindingData? {
        bind(to: workspace, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
    }

    /// The kind of parent to restore once the window is no longer macOS fullscreen, minimized, or hidden
    var parentKindOutsideMacosState: NonLeafTreeNodeKind? {
        if case .macos(let prevParentKind) = layoutReason { return prevParentKind }
        guard let parent else { return nil }
        return switch parent.cases {
            case .macosMinimizedWindowsContainer, .macosFullscreenWindowsContainer, .macosHiddenAppsWindowsContainer:
                parentKindBeforeMacosNativeCommand ?? parent.kind
            case .tilingContainer, .workspace, .macosPopupWindowsContainer:
                parent.kind
        }
    }

    /// For macos-native-* commands, which move the window before macOS reports its new state. `layoutReason` must stay
    /// as is until then, otherwise normalizeLayoutReason() would move the window back right away
    @MainActor
    func bindByMacosNativeCommand(to container: NonLeafTreeNodeObject) {
        parentKindBeforeMacosNativeCommand = parentKindOutsideMacosState
        bind(to: container, adaptiveWeight: 1, index: INDEX_BIND_LAST)
    }

    func asMacWindow() -> MacWindow { self as! MacWindow }
}

struct FloatingFullscreenRestore {
    let frame: Rect
    let monitorVisibleRect: Rect
}
