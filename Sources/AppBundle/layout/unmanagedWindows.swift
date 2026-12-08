import AppKit
import Common

/// Track the window's native monitor without changing its frame. Keeping the model in sync
/// makes shortcuts work after a window is dragged across displays while management is off.
@MainActor
func syncUnmanagedWindow(_ window: Window, admissionCheck: @MainActor () async throws -> Void = {}) async throws {
    try await admissionCheck()
    guard window.layoutReason == .standard,
          let parent = window.parent,
          parent is Workspace || parent is TilingContainer,
          let rect = try await window.getAxRect(),
          // A refresh can run during the query and garbage-collect the window if it was closed. Binding it then
          // would bring it back as a ghost that no refresh collects. Skip it too if something else moved it meanwhile
          window.parent === parent
    else { return }
    try await admissionCheck()
    let workspace = rect.center.monitorApproximation.activeWorkspace
    if window.nodeWorkspace != workspace {
        resetClosedWindowsCache()
        let wasFocused = focus.windowOrNil == window
        let container: NonLeafTreeNodeObject = window.isFloating ? workspace : workspace.rootTilingContainer
        window.bind(to: container, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
        if wasFocused { _ = window.focusWindow() }
    }
}

/// Preserve size and relative position, clamping the top left so smaller monitors remain usable.
func windowPositionOnMonitor(_ window: Rect, from source: Rect, to destination: Rect) -> CGPoint {
    let x = destination.minX + (window.minX - source.minX) / source.width * destination.width
    let y = destination.minY + (window.minY - source.minY) / source.height * destination.height
    return CGPoint(
        x: x.coerce(in: destination.minX ... max(destination.minX, destination.maxX - window.width)),
        y: y.coerce(in: destination.minY ... max(destination.minY, destination.maxY - window.height)),
    )
}

/// A floating window can sit in a hiding corner although Airlock has no record of hiding it, for example when an
/// earlier Airlock process hid it and quit without bringing it back. Layout leaves such a window where it is, and macOS
/// won't let the user drag it back, so detection and pausing move it onto the nearest monitor. Tiling windows don't
/// need this, because layout moves every one of them into its tile.
@MainActor
func bringBackStrandedFloatingWindow(_ window: Window, admissionCheck: @MainActor () async throws -> Void = {}) async throws {
    guard window.layoutReason == .standard, window.isFloating, let parent = window.parent,
          let rect = try await window.getAxRect(),
          window.parent === parent // Skip a window that closed or moved during the query
    else { return }
    try await admissionCheck()
    if let topLeft = strandedWindowTopLeftOnScreen(rect, monitors: monitors.map(\.visibleRect)) {
        window.setAxFrame(topLeft, nil)
    }
}

/// Narrower or shorter than this on every monitor, a window is too small a sliver to find and drag
private let strandedWindowMaxVisibleSide: CGFloat = 40

/// Where to move a window that shows less than a grabbable sliver on every monitor, or nil when it is visible enough.
/// It goes to the monitor showing the largest part of it, or the nearest monitor, at the spot closest to where it is.
func strandedWindowTopLeftOnScreen(_ window: Rect, monitors: [Rect]) -> CGPoint? {
    let overlaps = monitors.map { monitor in
        (monitor, width: min(window.maxX, monitor.maxX) - max(window.minX, monitor.minX),
         height: min(window.maxY, monitor.maxY) - max(window.minY, monitor.minY))
    }
    if overlaps.contains(where: { $0.width >= strandedWindowMaxVisibleSide && $0.height >= strandedWindowMaxVisibleSide }) {
        return nil
    }
    let showing = overlaps.filter { $0.width > 0 && $0.height > 0 }
    guard let target = showing.max(by: { $0.width * $0.height < $1.width * $1.height })?.0
        ?? monitors.min(by: { window.center.distance(toOuterFrame: $0) < window.center.distance(toOuterFrame: $1) })
    else { return nil }
    return CGPoint(
        x: window.minX.coerce(in: target.minX ... max(target.minX, target.maxX - window.width)),
        y: window.minY.coerce(in: target.minY ... max(target.minY, target.maxY - window.height)),
    )
}
