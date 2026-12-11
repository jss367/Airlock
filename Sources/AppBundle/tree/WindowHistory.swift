import AppKit
import Common

/// A weak reference prevents a reused window ID from receiving another window's undo.
@MainActor
final class WindowPlacement {
    @TaskLocal static var recording: WindowPlacement?

    static func note(_ frame: Rect, for window: Window) {
        if recording?.window === window { recording?.frame = frame }
    }

    weak var window: Window?
    var workspaceName: String
    let tiling: SavedContainer
    let floating: Bool
    let fullscreen: Bool
    let noGaps: Bool
    let fullscreenRestore: FloatingFullscreenRestore?
    let size: CGSize?
    var frame: Rect?
    let position: CGPoint?
    weak var parent: TilingContainer?
    let index: Int
    let weight: CGFloat
    let managed: Bool
    let priorOrigin: WindowPlacement?

    init?(_ window: Window) {
        guard let workspace = window.nodeWorkspace, window.layoutReason == .standard,
              window.isFloating || window.parent is TilingContainer else { return nil }
        self.window = window
        workspaceName = workspace.name
        tiling = SavedContainer(workspace.rootTilingContainer)
        floating = window.isFloating
        fullscreen = window.isFullscreen
        noGaps = window.noOuterGapsInFullscreen
        fullscreenRestore = window.floatingFullscreenRestore
        size = window.lastFloatingSize
        frame = window.lastFloatingFrame
        position = (window as? MacWindow)?.prevUnhiddenProportionalPositionInsideWorkspaceRect
        parent = window.parent as? TilingContainer
        index = window.ownIndex ?? 0
        weight = getWeightOrNil(window) ?? WEIGHT_AUTO
        managed = config.enableWindowManagement
        priorOrigin = window.summonOrigin
    }

    static func before(_ command: any Command, _ env: CmdEnv) -> WindowPlacement? {
        switch command.info.kind {
            case .move, .moveNodeToWorkspace, .moveNodeToMonitor, .windowFrame, .resize, .layout, .fullscreen,
                 .balanceSizes, .flattenWorkspaceTree, .joinWith, .split, .swap:
                guard let window = command.args.resolveTargetOrReportError(env, CmdIo(stdin: .emptyStdin))?.windowOrNil else { return nil }
                return WindowPlacement(window)
            default: return nil
        }
    }

    func restore(sendBack: Bool, io: CmdIo) -> Bool {
        guard let window, window.isBound, window.layoutReason == .standard,
              Window.get(byId: window.windowId) === window, window.isFloating || window.parent is TilingContainer
        else { return io.err("The original window is no longer available") }
        guard managed == config.enableWindowManagement else { return io.err("Window management changed since this action") }
        let destination = Workspace.get(byName: workspaceName)
        if managed {
            if floating {
                window.bindAsFloatingWindow(to: destination)
                // balance-sizes and flatten-workspace-tree change the tiled windows even when a floating window is the target
                if !sendBack { restoreTilingTree(tiling, in: destination) }
            } else if sendBack, let parent, parent.nodeWorkspace === destination, parent !== window.parent {
                window.bind(to: parent, adaptiveWeight: weight, index: min(index, parent.children.count))
            } else {
                if window.nodeWorkspace !== destination || window.isFloating {
                    window.bind(to: destination.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
                }
                restoreTilingTree(tiling, in: destination)
            }
        }
        window.isFullscreen = fullscreen
        window.noOuterGapsInFullscreen = noGaps
        window.floatingFullscreenRestore = fullscreenRestore
        window.lastFloatingSize = size
        if floating || !managed {
            if let position, managed {
                window.restoreUnhiddenProportionalPosition(position)
                if let size { window.setAxFrame(nil, size) }
            } else if let frame {
                window.setAxFrame(frame.topLeftCorner, frame.size)
                window.lastFloatingFrame = frame
            }
        }
        window.summonOrigin = priorOrigin
        if !sendBack { _ = window.focusWindow() }
        resetClosedWindowsCache()
        return true
    }
}

@MainActor let windowHistory = WindowHistory()

@MainActor
final class WindowHistory {
    private(set) var last: WindowPlacement?

    func reset() { last = nil }
    func record(_ placement: WindowPlacement) { last = placement }

    func undo(_ io: CmdIo) -> Bool {
        guard let last else { return io.err("No window action to undo") }
        guard last.restore(sendBack: false, io: io) else { return false }
        reset()
        return true
    }

    func sendBack(_ window: Window?, _ io: CmdIo) -> Bool {
        guard let window, let origin = window.summonOrigin else { return io.err("This window was not summoned") }
        guard config.enableWindowManagement else { return reportWindowManagementIsOff(io, "Sending a window back") }
        let before = WindowPlacement(window)
        guard origin.restore(sendBack: true, io: io) else { return false }
        last = before
        return true
    }
}

@MainActor
func rememberSummon(_ window: Window) {
    guard let before = WindowPlacement(window) else { return }
    windowHistory.record(before)
    if window.summonOrigin == nil { window.summonOrigin = before }
}
