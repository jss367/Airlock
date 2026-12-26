import AppKit
import Combine
import Common
import HotKey

// MARK: - Data Model

struct OverviewWindow: Identifiable {
    let id: UInt32 // windowId
    let appName: String
    /// The window's own title. Empty until it has been read, and for windows that have none
    var title: String
    let icon: NSImage?
    /// Where the window sits on its workspace's monitor, in unit coordinates. nil when macOS doesn't report it
    var unitFrame: CGRect? = nil
    /// Position in the window server's front-to-back order
    var stackingOrder: Int = 0

    var displayTitle: String { title.isEmpty ? appName : title }
}

struct OverviewWorkspace: Identifiable {
    var id: String { name }
    let name: String
    let isFocused: Bool
    var windows: [OverviewWindow]
    /// Width over height of the workspace's monitor
    var monitorAspectRatio: CGFloat = 1.6
    /// One-based index in NSScreen.screens, including for a hidden workspace
    var monitorId: Int = 1
}

/// What Return or a click opens
enum WorkspaceOverviewTarget: Hashable {
    case workspace(String)
    case window(UInt32)
}

// MARK: - Hints

/// The letters hints are made of, most comfortable first (the same set as Vimium's link hints)
let workspaceOverviewHintAlphabet: [Character] = Array("sadfjklewcmpgh")

/// `count` hints, none the start of another, so typing a whole hint picks it at once.
/// Single letters run out first, then the earliest letters become prefixes of two-letter hints, and so on
func workspaceOverviewHints(count: Int, alphabet: [Character] = workspaceOverviewHintAlphabet) -> [String] {
    guard count > 0, alphabet.count > 1 else { return [] }
    var hints = [""]
    var used = 0 // hints[..<used] became prefixes of longer hints
    while hints.count - used < count || hints.count == 1 {
        let prefix = hints[used]
        used += 1
        hints += alphabet.map { prefix + String($0) }
    }
    return Array(hints[used ..< used + count])
}

/// Assign workspace keys before hiding empty workspaces so the keys stay stable.
func overviewTargetHints(workspaces: [OverviewWorkspace], preferences: Config) -> [WorkspaceOverviewTarget: String] {
    var names = Array(preferences.persistentWorkspaces)
    for workspace in workspaces where !names.contains(workspace.name) { names.append(workspace.name) }
    var keys = preferences.workspaceHints
    var free = hintCharacters.filter { $0 != "x" && !keys.values.contains(String($0)) }
    var overflow = 0
    for name in names where keys[name] == nil {
        if let initial = name.lowercased().first, let index = free.firstIndex(of: initial) {
            keys[name] = String(free.remove(at: index))
        } else if !free.isEmpty {
            keys[name] = String(free.removeFirst())
        } else {
            // Window hints after X start with a letter other than W. Use X0–X9 first,
            // then keep the XW prefix and final A so XW10A can't trigger while typing XW100A.
            keys[name] = overflow < 10 ? "x\(overflow)" : "xw\(overflow)a"
            overflow += 1
        }
    }
    var result: [WorkspaceOverviewTarget: String] = [:]
    let listed = workspaces.filter { $0.isFocused || !$0.windows.isEmpty }
    for workspace in listed { result[.workspace(workspace.name)] = keys[workspace.name] }

    // Windows can borrow letters from any workspace missing from the overview.
    let windows = listed.flatMap(\.windows)
    let reserved = Set(result.values.compactMap(\.first))
    let available = workspaceOverviewHintAlphabet.filter { !reserved.contains($0) }
    let hints: [String]
    if available.count < 5 {
        // Keep the remaining single keys. A tiny alphabet would make longer hints grow quickly.
        let singles = available.prefix(windows.count).map(String.init)
        let suffixAlphabet = workspaceOverviewHintAlphabet.filter { $0 != "w" } // XW is for workspaces
        let suffixes = workspaceOverviewHints(count: windows.count - singles.count, alphabet: suffixAlphabet)
        hints = singles + suffixes.map { "x" + $0 }
    } else {
        hints = workspaceOverviewHints(count: windows.count, alphabet: available)
    }
    for (window, hint) in zip(windows, hints) {
        result[.window(window.id)] = hint
    }
    return result
}

// MARK: - Layout

struct WorkspaceOverviewDisplay {
    let frame: CGRect
    /// Nil shows the full overview. Otherwise only this monitor's workspaces are shown.
    let monitorId: Int?
    let columns: Int

    func includes(_ workspace: OverviewWorkspace) -> Bool {
        monitorId == nil || monitorId == workspace.monitorId
    }

    /// Frames are in NSScreen order. The first panel owns the keyboard and loads previews once.
    static func panels(frames: [CGRect], activeIndex: Int, mode: WorkspaceOverviewMode) -> [Self] {
        guard !frames.isEmpty else { return [] }
        let active = frames.indices.contains(activeIndex) ? activeIndex : 0
        let indices = mode == .active ? [active] : [active] + frames.indices.filter { $0 != active }
        // Keep mirrored rows identical so Up and Down make sense on every display.
        let sharedWidth = frames.map(\.width).min() ?? frames[active].width
        return indices.map { index in
            let frame = frames[index]
            return Self(
                frame: frame,
                monitorId: mode == .perMonitor && frames.count > 1 ? index + 1 : nil,
                columns: WorkspaceOverviewLayout.gridColumns(availableWidth: mode == .mirror ? sharedWidth : frame.width),
            )
        }
    }
}

enum WorkspaceOverviewLayout {
    static let horizontalPadding: CGFloat = 40
    static let tileSpacing: CGFloat = 16
    static let tilePadding: CGFloat = 8
    static let tileMinWidth: CGFloat = 250
    static let tileMaxWidth: CGFloat = 350
    static let cardThumbnailSize = CGSize(width: 180, height: 110)

    /// As many window tiles per row as fit at their minimum width. Up and Down move by this many windows
    static func gridColumns(availableWidth: CGFloat) -> Int {
        let usable = availableWidth - 2 * horizontalPadding
        return max(1, Int((usable + tileSpacing) / (tileMinWidth + tileSpacing)))
    }

    static func tileWidth(availableWidth: CGFloat, columns: Int) -> CGFloat {
        let usable = availableWidth - 2 * horizontalPadding - CGFloat(columns - 1) * tileSpacing
        return max(1, min(tileMaxWidth, floor(usable / CGFloat(columns))))
    }
}

// MARK: - Observable State

@MainActor
final class WorkspaceOverviewState: ObservableObject {
    @Published private(set) var workspaces: [OverviewWorkspace]
    @Published private(set) var selectedWorkspaceIndex: Int
    /// The selected window of the selected workspace, or nil while the selection is on the workspace bar
    @Published private(set) var selectedWindowIndex: Int?
    @Published var thumbnails: [UInt32: CGImage]
    /// The letters typed so far toward a hint
    @Published private(set) var typedHint = ""
    /// What to type to open each workspace and window: workspaces first, then windows in list order
    let hints: [WorkspaceOverviewTarget: String]
    private let displays: [WorkspaceOverviewDisplay]

    /// With dozens of persistent workspaces most are empty, so only the focused one is listed without windows
    init(workspaces: [OverviewWorkspace], thumbnails: [UInt32: CGImage] = [:], displays: [WorkspaceOverviewDisplay] = []) {
        self.displays = displays
        var listed = workspaces.filter { $0.isFocused || !$0.windows.isEmpty }
        if displays.first?.monitorId != nil {
            // Traverse each bar left to right before crossing to the next screen. Allocate hints
            // in the original order so moving a monitor doesn't change the keys.
            let ordered = displays.sorted {
                $0.frame.minX == $1.frame.minX ? $0.frame.maxY > $1.frame.maxY : $0.frame.minX < $1.frame.minX
            }
            listed = ordered.flatMap { display in listed.filter(display.includes) }
        }
        self.workspaces = listed
        self.selectedWorkspaceIndex = listed.firstIndex(where: \.isFocused) ?? 0
        self.thumbnails = thumbnails
        self.hints = overviewTargetHints(workspaces: workspaces, preferences: config)
    }

    var selectedWorkspace: OverviewWorkspace? { workspaces[safe: selectedWorkspaceIndex] }

    var selectedWindow: OverviewWindow? {
        selectedWindowIndex.flatMap { selectedWorkspace?.windows[safe: $0] }
    }

    var selectedTarget: WorkspaceOverviewTarget? {
        if let selectedWindow { return .window(selectedWindow.id) }
        return selectedWorkspace.map { .workspace($0.name) }
    }

    /// Every window, starting with the selected workspace's so the thumbnails on screen load first
    var windowIdsFromSelectedWorkspace: [UInt32] {
        let start = min(selectedWorkspaceIndex, workspaces.count)
        return (workspaces[start...] + workspaces[..<start]).flatMap { $0.windows.map(\.id) }
    }

    // MARK: Keyboard

    func move(_ direction: CardinalDirection) {
        typedHint = ""
        guard let workspace = selectedWorkspace else { return }
        let count = workspace.windows.count
        guard let index = selectedWindowIndex else {
            switch direction {
                case .left: selectedWorkspaceIndex = max(0, selectedWorkspaceIndex - 1)
                case .right: selectedWorkspaceIndex = min(workspaces.count - 1, selectedWorkspaceIndex + 1)
                case .down: if count > 0 { selectedWindowIndex = 0 }
                case .up: break
            }
            return
        }
        let gridColumns = displays.first { $0.includes(workspace) }?.columns ?? 1
        switch direction {
            case .left: selectedWindowIndex = max(0, index - 1)
            case .right: selectedWindowIndex = min(count - 1, index + 1)
            // From the top row, back to the workspace bar
            case .up: selectedWindowIndex = index >= gridColumns ? index - gridColumns : nil
            case .down:
                if index + gridColumns < count {
                    selectedWindowIndex = index + gridColumns
                } else if index / gridColumns < (count - 1) / gridColumns {
                    selectedWindowIndex = count - 1 // The last row is shorter than this column
                }
        }
    }

    /// Tab and Shift+Tab: step through the selected workspace's windows, entering them from the workspace bar
    func cycleWindow(offset: Int) {
        typedHint = ""
        guard let count = selectedWorkspace?.windows.count, count > 0 else { return }
        if let index = selectedWindowIndex {
            selectedWindowIndex = (index + offset % count + count) % count
        } else {
            selectedWindowIndex = offset < 0 ? count - 1 : 0
        }
    }

    /// Add a typed letter. Returns the target once the letters spell out its whole hint.
    /// A letter that leads to no hint is ignored
    func typeHint(_ letter: Character) -> WorkspaceOverviewTarget? {
        let typed = typedHint + String(letter).lowercased()
        if let target = hints.first(where: { $0.value == typed })?.key {
            typedHint = ""
            return target
        }
        if hints.values.contains(where: { $0.hasPrefix(typed) }) { typedHint = typed }
        return nil
    }

    func deleteHintLetter() {
        typedHint = String(typedHint.dropLast())
    }

    func clearTypedHint() {
        typedHint = ""
    }

    // MARK: Titles

    /// Read each window's real title, handing over every title found
    func refreshWindowTitles(
        readTitle: @MainActor (UInt32) async -> String? = { id in
            guard let window = Window.get(byId: id) else { return nil }
            return try? await window.title
        },
        onTitle: @MainActor (UInt32, String) -> Void = { _, _ in },
    ) async {
        for windowId in windowIdsFromSelectedWorkspace {
            guard !Task.isCancelled else { return }
            guard let title = await readTitle(windowId),
                  !title.isEmpty, !Task.isCancelled
            else { continue }
            onTitle(windowId, title)
            setTitle(title, forWindow: windowId)
        }
    }

    func setTitle(_ title: String, forWindow windowId: UInt32) {
        for workspaceIndex in workspaces.indices {
            guard let windowIndex = workspaces[workspaceIndex].windows.firstIndex(where: { $0.id == windowId }) else { continue }
            if workspaces[workspaceIndex].windows[windowIndex].title != title {
                workspaces[workspaceIndex].windows[windowIndex].title = title
            }
            return
        }
    }
}

// MARK: - Keys

/// What a key does while the overview is open
enum WorkspaceOverviewKeyAction: Equatable {
    case move(CardinalDirection)
    case cycleWindow(offset: Int)
    case activate
    case close
    case typeHint(Character)
    case deleteHintLetter
}

/// The overview's action for a key press, or nil for keys it doesn't use.
/// `typed` is the character the key types, or nil when Command, Control, or Option is held
func workspaceOverviewKeyAction(keyCode: UInt16, hasShift: Bool, typed: String? = nil) -> WorkspaceOverviewKeyAction? {
    if let typed, typed.count == 1, let letter = typed.lowercased().first, hintCharacters.contains(letter) {
        return .typeHint(letter)
    }
    return switch keyCode {
        case 123: .move(.left)
        case 124: .move(.right)
        case 125: .move(.down)
        case 126: .move(.up)
        case 48: .cycleWindow(offset: hasShift ? -1 : 1) // Tab
        case 36, 76: .activate // Return, keypad Enter
        case 53: .close // Escape
        case 51: .deleteHintLetter // Delete
        default: nil
    }
}

/// Whether the key is bound to `workspace-overview` in any mode of the config. The key that opens the
/// overview also closes it, even if its hotkey isn't delivered while the overview has the keyboard
func isWorkspaceOverviewShortcut(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, _ config: Config) -> Bool {
    let relevantModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
    return config.modes.values.contains { mode in
        mode.bindings.values.contains { binding in
            binding.keyCode.carbonKeyCode == UInt32(keyCode) &&
                binding.modifiers.intersection(relevantModifiers) == modifiers.intersection(relevantModifiers) &&
                binding.commands.contains { $0 is WorkspaceOverviewCommand }
        }
    }
}
