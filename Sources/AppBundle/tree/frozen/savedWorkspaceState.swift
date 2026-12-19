import AppKit
import Common

/// Which workspace each window was on, saved when Airlock quits and applied when it starts again.
///
/// Apps keep their window ids while they run, so after a restart of Airlock alone every window is found again.
/// Each window also records its app's pid, because macOS reuses window ids after a logout or reboot.
struct SavedWorkspaceState: Codable, Equatable {
    static let currentVersion = 1

    var version: Int = currentVersion
    var workspaces: [SavedWorkspace]
    var visibleWorkspaces: [SavedMonitor]
    var focusedWorkspace: String
}

struct SavedMonitor: Codable, Equatable {
    var topLeftCorner: CGPoint
    var visibleWorkspace: String
}

struct SavedWorkspace: Codable, Equatable {
    var name: String
    var tiling: SavedContainer
    /// Floating windows, plus windows that macOS holds in fullscreen or in a hidden app and that were floating before.
    /// Such windows that were tiled are saved at the end of `tiling`
    var floating: [SavedWindow]
}

struct SavedContainer: Codable, Equatable {
    var children: [SavedNode]
    var layout: Layout
    var orientation: Orientation
    var weight: CGFloat
}

indirect enum SavedNode: Codable, Equatable {
    case window(SavedWindow)
    case container(SavedContainer)
}

struct SavedWindow: Codable, Equatable {
    var id: UInt32
    var pid: Int32
    var weight: CGFloat = 1
    /// Where a floating window's top-left corner was, as a fraction of its monitor's width and height
    var position: CGPoint? = nil
}

// MARK: - Saving

extension SavedWorkspaceState {
    /// `floatingPosition` returns where a floating window sits on its monitor, as a fraction of the monitor's size
    @MainActor
    static func capture(floatingPosition: (Window) -> CGPoint?) -> SavedWorkspaceState {
        let workspaces: [SavedWorkspace] = Workspace.all.compactMap { workspace in
            let unconventional =
                (workspace.existingMacOsNativeFullscreenWindowsContainer?.children ?? []) +
                (workspace.existingMacOsNativeHiddenAppsWindowsContainer?.children ?? [])
            // Saved by the kind of parent they return to, so a tiled window doesn't come back floating
            let unconventionalWindows = unconventional.compactMap { $0 as? Window }
            let unconventionalTiling = unconventionalWindows.filter { $0.parentKindOutsideMacosState == .tilingContainer }
            let unconventionalFloating = unconventionalWindows.filter { $0.parentKindOutsideMacosState != .tilingContainer }
            let floating =
                workspace.floatingWindows.map { SavedWindow(id: $0.windowId, pid: $0.app.pid, position: floatingPosition($0)) } +
                unconventionalFloating.map { SavedWindow(id: $0.windowId, pid: $0.app.pid) }
            var tiling = SavedContainer(workspace.rootTilingContainer)
            // They have no tiling weight of their own, so they get their siblings' average when restored
            tiling.children += unconventionalTiling.map { .window(SavedWindow(id: $0.windowId, pid: $0.app.pid, weight: WEIGHT_AUTO)) }
            if floating.isEmpty && tiling.children.isEmpty { return nil }
            return SavedWorkspace(name: workspace.name, tiling: tiling, floating: floating)
        }
        return SavedWorkspaceState(
            workspaces: workspaces,
            visibleWorkspaces: monitors.map { SavedMonitor(topLeftCorner: $0.rect.topLeftCorner, visibleWorkspace: $0.activeWorkspace.name) },
            focusedWorkspace: focus.workspace.name,
        )
    }
}

extension SavedContainer {
    @MainActor init(_ container: TilingContainer) {
        children = container.children.compactMap {
            switch $0.nodeCases {
                case .window(let w): .window(SavedWindow(id: w.windowId, pid: w.app.pid, weight: getWeightOrNil(w) ?? 1))
                case .tilingContainer(let c): .container(SavedContainer(c))
                default: nil
            }
        }
        layout = container.layout
        orientation = container.orientation
        weight = getWeightOrNil(container) ?? 1
    }
}

/// Do not replace the recovery file until startup has finished rebuilding the window tree.
@MainActor private var canSaveWorkspaceState = false
@MainActor private var didSaveWorkspaceState = false

/// Save a final snapshot at most once per run. Quitting from the menu saves before moving every window to the middle of its
/// screen, and a later save would record those middle positions instead of the real ones.
@MainActor
func saveWorkspaceState(deadline: DispatchTime) {
    guard !isUnitTest, canSaveWorkspaceState, config.enableWindowManagement, !didSaveWorkspaceState else { return }
    didSaveWorkspaceState = true
    let state = SavedWorkspaceState.capture { window in
        (window as? MacWindow)?.unhiddenProportionalPositionBlocking(deadline: deadline)
    }
    writeWorkspaceState(state)
}

@MainActor
func checkpointPosition(_ window: Window) -> CGPoint? {
    if let hidden = (window as? MacWindow)?.prevUnhiddenProportionalPositionInsideWorkspaceRect { return hidden }
    guard let frame = window.lastFloatingFrame, let monitor = window.nodeMonitor?.rect,
          monitor.width > 0, monitor.height > 0 else { return nil }
    return CGPoint(x: (frame.minX - monitor.minX) / monitor.width, y: (frame.minY - monitor.minY) / monitor.height)
}

/// Capture only cached geometry. A stalled app must never block the periodic checkpoint.
@MainActor
func startWorkspaceCheckpoints() {
    guard !isUnitTest, !serverArgs.isReadOnly else { return }
    canSaveWorkspaceState = true
    Task {
        var previous: SavedWorkspaceState?
        while !didSaveWorkspaceState {
            if !config.enableWindowManagement {
                try? FileManager.default.removeItem(at: savedWorkspaceStateUrl)
                previous = nil
            } else if canSaveWorkspaceState && sessionCoordinator.isEnabled {
                let state = SavedWorkspaceState.capture(floatingPosition: checkpointPosition)
                if state != previous, writeWorkspaceState(state) { previous = state }
            }
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
        }
    }
}

@discardableResult
func writeWorkspaceState(_ state: SavedWorkspaceState, to url: URL = savedWorkspaceStateUrl) -> Bool {
    do {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(to: url, options: .atomic)
        return true
    } catch {
        eprint("Can't save workspaces to \(url.path): \(error)")
        return false
    }
}

private var savedWorkspaceStateUrl: URL {
    URL.applicationSupportDirectory.appending(path: airlockAppId).appending(path: "workspace-state.json")
}

// MARK: - Restoring

private struct SavedWorkspaceRestoration {
    struct Entry {
        let workspace: String
        let window: SavedWindow
        let isFloating: Bool
    }

    /// Applied once, after the windows that were open at startup are registered
    var state: SavedWorkspaceState?
    /// Windows not seen yet. A window that registers late still goes back to its workspace
    var windows: [UInt32: Entry]
}

@MainActor private var savedWorkspaceRestoration: SavedWorkspaceRestoration? = nil

/// Keep the previous file until the first successful checkpoint, even if startup is interrupted.
@MainActor
func loadSavedWorkspaceState(from url: URL = savedWorkspaceStateUrl) {
    guard !serverArgs.isReadOnly, config.enableWindowManagement else { return }
    guard let data = try? Data(contentsOf: url) else { return }
    guard let state = try? JSONDecoder().decode(SavedWorkspaceState.self, from: data),
          state.version == SavedWorkspaceState.currentVersion
    else { return }
    beginRestoringSavedWorkspaces(state)
}

@MainActor
func beginRestoringSavedWorkspaces(_ state: SavedWorkspaceState?) {
    guard let state else {
        savedWorkspaceRestoration = nil
        return
    }
    var windows: [UInt32: SavedWorkspaceRestoration.Entry] = [:]
    for workspace in state.workspaces {
        for window in workspace.tiling.allWindows {
            windows[window.id] = .init(workspace: workspace.name, window: window, isFloating: false)
        }
        for window in workspace.floating {
            windows[window.id] = .init(workspace: workspace.name, window: window, isFloating: true)
        }
    }
    savedWorkspaceRestoration = SavedWorkspaceRestoration(state: state, windows: windows)
}

extension SavedWorkspaceState {
    /// Mirror the order in finishRestoringSavedWorkspaces. The focused workspace
    /// gets the last word if its display disappeared or a monitor rule changed.
    @MainActor
    func startupWorkspace(at point: CGPoint, screens: Set<CGPoint>) -> Workspace? {
        let focused = Workspace.get(byName: focusedWorkspace)
        let savedPoint = visibleWorkspaces.first { $0.visibleWorkspace == focusedWorkspace }?.topLeftCorner
        let focusPoint = focused.forceAssignedMonitor?.rect.topLeftCorner
            ?? savedPoint.flatMap { screens.contains($0) ? $0 : nil }
            ?? focused.workspaceMonitor.rect.topLeftCorner
        if point == focusPoint { return focused }
        guard let saved = visibleWorkspaces.first(where: { $0.topLeftCorner == point }) else { return nil }
        let workspace = Workspace.get(byName: saved.visibleWorkspace)
        if let forced = workspace.forceAssignedMonitor, forced.rect.topLeftCorner != point { return nil }
        return workspace
    }
}

/// Native focus can change the active workspace during the scan. Place new
/// windows on the workspace their monitor will show once restoration finishes.
@MainActor
private func placeNewWindowDuringStartup(_ window: Window) {
    guard let state = savedWorkspaceRestoration?.state, let monitor = window.nodeMonitor,
          window.isFloating || window.parent is TilingContainer,
          let destination = state.startupWorkspace(at: monitor.rect.topLeftCorner, screens: Set(monitors.map { $0.rect.topLeftCorner })),
          window.nodeWorkspace !== destination else { return }
    let parent: NonLeafTreeNodeObject = window.isFloating ? destination : destination.rootTilingContainer
    window.bind(to: parent, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
}

/// Only a window with a saved placement skips the normal detection rules.
@MainActor
func restoreSavedWorkspaceIfNeeded(newlyDetectedWindow window: Window) -> Bool {
    guard let entry = savedWorkspaceRestoration?.windows.removeValue(forKey: window.windowId),
          entry.window.pid == window.app.pid
    else {
        placeNewWindowDuringStartup(window)
        return false
    }
    let workspace = Workspace.get(byName: entry.workspace)
    if entry.isFloating {
        window.bindAsFloatingWindow(to: workspace)
        if let position = entry.window.position {
            window.restoreUnhiddenProportionalPosition(position)
        }
    } else {
        // Its exact place in the tiling tree is restored by finishRestoringSavedWorkspaces
        window.bind(to: workspace.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
    }
    return true
}

/// Rebuilds the tiling trees and shows the saved workspace on each monitor. Returns whether there was a state to apply
@MainActor
func finishRestoringSavedWorkspaces() -> Bool {
    guard let state = savedWorkspaceRestoration?.state else { return false }
    savedWorkspaceRestoration?.state = nil

    // Synchronized with the native focus during startup. Rebuilding the trees reorders the most recent windows,
    // so focusing the workspace alone could pick another window
    let prevFocusedWindow = focus.windowOrNil
    for saved in state.workspaces where !saved.tiling.allWindows.isEmpty {
        restoreTilingTree(saved.tiling, in: Workspace.get(byName: saved.name))
    }
    let topLeftCornerToMonitor = monitors.grouped { $0.rect.topLeftCorner }
    for saved in state.visibleWorkspaces {
        _ = topLeftCornerToMonitor[saved.topLeftCorner]?.singleOrNil()?
            .setActiveWorkspace(Workspace.get(byName: saved.visibleWorkspace))
    }
    if let prevFocusedWindow, prevFocusedWindow.nodeWorkspace?.name == state.focusedWorkspace {
        prevFocusedWindow.markAsMostRecentChild()
    }
    _ = Workspace.get(byName: state.focusedWorkspace).focusWorkspace()
    return true
}

/// Arranges the workspace's tiling windows as saved. Windows the saved tree doesn't have are appended to the root
@MainActor
@discardableResult
func restoreTilingTree(_ saved: SavedContainer, in workspace: Workspace) -> Bool {
    let prevRoot = workspace.rootTilingContainer
    let windows = prevRoot.allLeafWindowsRecursive
    let windowById = Dictionary(windows.map { ($0.windowId, $0) }, uniquingKeysWith: { first, _ in first })
    guard saved.allWindows.contains(where: { windowById[$0.id]?.app.pid == $0.pid }) else { return false }

    prevRoot.unbindFromParent()
    var placed: Set<UInt32> = []
    restoreTilingContainer(saved, parent: workspace, windowById: windowById, placed: &placed)
    let root = workspace.rootTilingContainer
    for window in windows where !placed.contains(window.windowId) {
        window.bind(to: root, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
    }
    return true
}

/// Empty containers left by windows that are gone are removed by the normalization that follows
@MainActor
private func restoreTilingContainer(_ saved: SavedContainer, parent: NonLeafTreeNodeObject, windowById: [UInt32: Window], placed: inout Set<UInt32>) {
    let container = TilingContainer(parent: parent, adaptiveWeight: saved.weight, saved.orientation, saved.layout, index: INDEX_BIND_LAST)
    for child in saved.children {
        switch child {
            case .window(let w):
                guard let window = windowById[w.id], window.app.pid == w.pid else { continue }
                window.bind(to: container, adaptiveWeight: w.weight, index: INDEX_BIND_LAST)
                placed.insert(w.id)
            case .container(let c):
                restoreTilingContainer(c, parent: container, windowById: windowById, placed: &placed)
        }
    }
}

extension SavedContainer {
    var allWindows: [SavedWindow] {
        children.flatMap {
            switch $0 {
                case .window(let w): [w]
                case .container(let c): c.allWindows
            }
        }
    }
}
