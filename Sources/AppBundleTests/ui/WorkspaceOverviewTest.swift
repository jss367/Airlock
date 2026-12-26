@testable import AppBundle
import AppKit
import Common
import XCTest

@MainActor
final class WorkspaceOverviewTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    override func tearDown() async throws {
        dismissMissionControl(restoreFocus: false)
    }

    // MARK: Command

    func testMissionControlStaysAnAliasOfWorkspaceOverview() {
        assertTrue(parseCommand("workspace-overview").cmdOrNil is WorkspaceOverviewCommand)
        assertTrue(parseCommand("mission-control").cmdOrNil is WorkspaceOverviewCommand)
        assertEquals(parseCommand("mission-control").cmdOrDie.args.description, "workspace-overview")
    }

    // MARK: Opening

    func testOpensWithoutWaitingForThumbnails() {
        toggleMissionControl()
        assertEquals(isMissionControlOpen, true)
        toggleMissionControl()
        assertEquals(isMissionControlOpen, false)
    }

    func testShortcutThatClosedTheOverviewDoesNotReopenIt() {
        toggleMissionControl()
        dismissWorkspaceOverviewFromShortcut()
        assertEquals(isMissionControlOpen, false)

        // The same key press arriving as the registered hotkey
        toggleMissionControl()
        assertEquals(isMissionControlOpen, false)

        // The next press opens it again
        toggleMissionControl()
        assertEquals(isMissionControlOpen, true)
    }

    // MARK: Multiple monitors

    private let screens = [
        CGRect(x: 0, y: 0, width: 1728, height: 1117),
        CGRect(x: -900, y: 0, width: 900, height: 1440),
    ]

    func testActiveOverviewShowsAllWorkspacesOnTheActiveScreenOnly() {
        let displays = WorkspaceOverviewDisplay.panels(frames: screens, activeIndex: 1, mode: .active)
        assertEquals(displays.map(\.frame), [screens[1]])
        assertNil(displays.first?.monitorId)
        assertEquals(displays.first?.columns, 3)
    }

    func testSingleScreenAlwaysShowsTheFullOverview() {
        for mode in [WorkspaceOverviewMode.active, .mirror, .perMonitor] {
            let displays = WorkspaceOverviewDisplay.panels(frames: [screens[0]], activeIndex: 0, mode: mode)
            assertEquals(displays.map(\.frame), [screens[0]])
            assertNil(displays.first?.monitorId)
            assertEquals(displays.first?.columns, 6)
        }
    }

    func testMirroredOverviewSharesRowsAndSelectionAcrossDifferentScreenSizes() {
        let displays = WorkspaceOverviewDisplay.panels(frames: screens, activeIndex: 1, mode: .mirror)
        assertEquals(displays.map(\.frame), [screens[1], screens[0]])
        assertEquals(displays.map(\.columns), [3, 3])
        let state = WorkspaceOverviewState(workspaces: [
            workspace("1", windows: [10, 11, 12, 13], isFocused: true),
            workspace("2", windows: [20], monitorId: 2),
        ], displays: displays)
        for display in displays {
            assertEquals(state.workspaces.filter(display.includes).map(\.name), ["1", "2"])
        }
        state.move(.down)
        state.move(.down)
        assertEquals(state.selectedTarget, .window(13))
        assertEquals(state.windowIdsFromSelectedWorkspace, [10, 11, 12, 13, 20])
    }

    func testPerMonitorNavigationFollowsScreenPositionsAndLocalColumnCounts() {
        let displays = WorkspaceOverviewDisplay.panels(frames: screens, activeIndex: 0, mode: .perMonitor)
        let workspaces = [
            workspace("1", windows: Array(10 ... 16), isFocused: true),
            workspace("2", windows: [20], monitorId: 2),
            workspace("3", windows: [30]),
            workspace("4", windows: [40, 41, 42, 43], monitorId: 2),
        ]
        let state = WorkspaceOverviewState(workspaces: workspaces, displays: displays)
        assertEquals(state.workspaces.filter(displays[0].includes).map(\.name), ["1", "3"])
        assertEquals(state.workspaces.filter(displays[1].includes).map(\.name), ["2", "4"])
        assertEquals(state.hints, WorkspaceOverviewState(workspaces: workspaces).hints)
        assertEquals(state.selectedTarget, .workspace("1"))
        state.move(.left)
        assertEquals(state.selectedTarget, .workspace("4"))
        state.move(.down)
        state.move(.down)
        assertEquals(state.selectedTarget, .window(43))
        state.move(.up)
        state.move(.up)
        state.move(.right)
        state.move(.down)
        state.move(.down)
        assertEquals(state.selectedTarget, .window(16))
        assertEquals(state.typeHint("2"), .workspace("2"))
    }

    // MARK: Workspace list

    func testNicknamesExpandLettersWithoutChangingJumpTargets() {
        config.workspaceNicknames = ["M": "Money", "W": "work", "Z": "Shared", "1": "1Password", "A": "a"]
        for (name, expected) in [("M", "M(oney)"), ("W", "W(ork)"), ("Z", "Z (Shared)"), ("1", "1 (1Password)"), ("A", "A"), ("B", "B")] {
            let display = config.workspaceDisplayName(name)
            assertEquals(display.name + display.suffix, expected)
        }
        assertEquals(config.workspaceDisplayName("M").fullName, "M (Money)")
        let state = WorkspaceOverviewState(workspaces: [workspace("M", windows: [10]), workspace("W", windows: [20])])
        assertEquals(state.typeHint("m"), .workspace("M"))
        assertEquals(state.typeHint("w"), .workspace("W"))
    }

    func testEmptyWorkspacesAreLeftOutExceptTheFocusedOne() {
        let state = WorkspaceOverviewState(workspaces: [
            workspace("1", windows: [10]),
            workspace("2", windows: []),
            workspace("3", windows: [], isFocused: true),
            workspace("4", windows: []),
            workspace("5", windows: [50]),
        ])
        assertEquals(state.workspaces.map(\.name), ["1", "3", "5"])
        assertEquals(state.selectedWorkspace?.name, "3")
        assertEquals(state.selectedTarget, .workspace("3"))
    }

    func testThumbnailsLoadFromTheSelectedWorkspaceOnward() {
        let state = WorkspaceOverviewState(workspaces: [
            workspace("1", windows: [10, 11]),
            workspace("2", windows: [20], isFocused: true),
            workspace("3", windows: [30]),
        ])
        assertEquals(state.windowIdsFromSelectedWorkspace, [20, 30, 10, 11])
    }

    // MARK: Keyboard

    func testLeftAndRightMoveAcrossWorkspacesAndStopAtTheEnds() {
        let state = WorkspaceOverviewState(workspaces: [
            workspace("1", windows: [10]),
            workspace("2", windows: [20], isFocused: true),
            workspace("3", windows: [30]),
        ])
        state.move(.right)
        state.move(.right)
        assertEquals(state.selectedTarget, .workspace("3"))
        state.move(.left)
        state.move(.left)
        state.move(.left)
        assertEquals(state.selectedTarget, .workspace("1"))
        // Up has nowhere to go from the workspace bar
        state.move(.up)
        assertEquals(state.selectedTarget, .workspace("1"))
    }

    func testDownMovesIntoTheWindowsAndUpComesBack() {
        let state = WorkspaceOverviewState(
            workspaces: [workspace("1", windows: [10, 11, 12, 13, 14], isFocused: true)],
            displays: [WorkspaceOverviewDisplay(frame: .zero, monitorId: nil, columns: 3)],
        )
        state.move(.down)
        assertEquals(state.selectedTarget, .window(10))
        state.move(.right)
        state.move(.right)
        state.move(.right)
        assertEquals(state.selectedTarget, .window(13)) // wraps onto the next row
        state.move(.left)
        assertEquals(state.selectedTarget, .window(12))
        // Nothing is below the third column, so Down lands on the last window
        state.move(.down)
        assertEquals(state.selectedTarget, .window(14))
        state.move(.down)
        assertEquals(state.selectedTarget, .window(14))
        state.move(.right)
        assertEquals(state.selectedTarget, .window(14))
        state.move(.up)
        assertEquals(state.selectedTarget, .window(11))
        state.move(.up)
        assertEquals(state.selectedTarget, .workspace("1"))
    }

    func testDownStaysOnTheBarOfAnEmptyWorkspace() {
        let state = WorkspaceOverviewState(workspaces: [workspace("1", windows: [], isFocused: true)])
        state.move(.down)
        state.cycleWindow(offset: 1)
        assertEquals(state.selectedTarget, .workspace("1"))
    }

    func testTabCyclesThroughTheSelectedWorkspacesWindows() {
        let state = WorkspaceOverviewState(workspaces: [
            workspace("1", windows: [10, 11, 12], isFocused: true),
            workspace("2", windows: [20]),
        ])
        state.cycleWindow(offset: 1)
        assertEquals(state.selectedTarget, .window(10))
        state.cycleWindow(offset: -1)
        assertEquals(state.selectedTarget, .window(12))
        state.cycleWindow(offset: 1)
        assertEquals(state.selectedTarget, .window(10))

        // Shift+Tab from the workspace bar starts at the last window
        state.move(.up)
        state.cycleWindow(offset: -1)
        assertEquals(state.selectedTarget, .window(12))
    }

    func testKeyActions() {
        assertEquals(workspaceOverviewKeyAction(keyCode: 123, hasShift: false), .move(.left))
        assertEquals(workspaceOverviewKeyAction(keyCode: 124, hasShift: false), .move(.right))
        assertEquals(workspaceOverviewKeyAction(keyCode: 125, hasShift: false), .move(.down))
        assertEquals(workspaceOverviewKeyAction(keyCode: 126, hasShift: false), .move(.up))
        assertEquals(workspaceOverviewKeyAction(keyCode: 48, hasShift: false), .cycleWindow(offset: 1))
        assertEquals(workspaceOverviewKeyAction(keyCode: 48, hasShift: true), .cycleWindow(offset: -1))
        assertEquals(workspaceOverviewKeyAction(keyCode: 36, hasShift: false), .activate)
        assertEquals(workspaceOverviewKeyAction(keyCode: 53, hasShift: false), .close)
        assertEquals(workspaceOverviewKeyAction(keyCode: 51, hasShift: false), .deleteHintLetter)
        assertNil(workspaceOverviewKeyAction(keyCode: 0, hasShift: false)) // a with Command held
        assertEquals(workspaceOverviewKeyAction(keyCode: 0, hasShift: false, typed: "a"), .typeHint("a"))
        assertEquals(workspaceOverviewKeyAction(keyCode: 0, hasShift: true, typed: "A"), .typeHint("a"))
        assertEquals(workspaceOverviewKeyAction(keyCode: 16, hasShift: false, typed: "y"), .typeHint("y"))
        assertEquals(workspaceOverviewKeyAction(keyCode: 36, hasShift: false, typed: "\r"), .activate)
    }

    // MARK: Hints

    func testHintsUseSingleLettersUntilTheyRunOut() {
        assertEquals(workspaceOverviewHints(count: 0), [])
        assertEquals(workspaceOverviewHints(count: 3), ["s", "a", "d"])
        assertEquals(workspaceOverviewHints(count: 14).count, 14)
        // One more than the alphabet: s becomes a prefix
        let fifteen = workspaceOverviewHints(count: 15)
        assertEquals(Array(fifteen.prefix(2)), ["a", "d"])
        assertEquals(Array(fifteen.suffix(2)), ["ss", "sa"])
    }

    func testNoHintIsTheStartOfAnother() {
        for count in [1, 14, 15, 30, 196, 197, 500] {
            let hints = workspaceOverviewHints(count: count)
            assertEquals(hints.count, count)
            assertEquals(Set(hints).count, count)
            for hint in hints {
                XCTAssertFalse(hints.contains { $0 != hint && $0.hasPrefix(hint) }, "\(hint) starts another hint")
            }
        }
    }

    func testWindowsReuseLettersFromHiddenPersistentWorkspaces() {
        config.persistentWorkspaces = .init("123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init) + ["10", "11"])
        let state = WorkspaceOverviewState(workspaces: [
            workspace("1", windows: Array(1 ... 15), isFocused: true),
            workspace("A", windows: []),
            workspace("E", windows: [16, 17]),
        ])
        assertEquals(state.typeHint("1"), .workspace("1"))
        assertEquals(state.typeHint("e"), .workspace("E"))
        assertEquals(state.typeHint("a"), .window(1))
        let hints = (1 ... 17).compactMap { state.hints[.window(UInt32($0))] }
        XCTAssertFalse(hints.contains { $0.hasPrefix("x") })
        assertEquals(hints.count(where: { $0.count == 1 }), 12)
        assertEquals(hints.count(where: { $0.count == 2 }), 5)
        assertNil(state.typeHint("s"))
        assertEquals(state.typeHint("s"), .window(13))
    }

    func testWorkspaceReclaimsItsConfiguredLetterWheneverListed() {
        config.workspaceHints = ["Mail": "s"]
        let home = workspace("1", windows: [1])
        let hidden = WorkspaceOverviewState(workspaces: [home, workspace("Mail", windows: [])])
        assertEquals(hidden.typeHint("s"), .window(1))

        for mail in [workspace("Mail", windows: [2]), workspace("Mail", windows: [], isFocused: true)] {
            let visible = WorkspaceOverviewState(workspaces: [home, mail])
            assertEquals(visible.typeHint("s"), .workspace("Mail"))
            assertEquals(visible.typeHint("a"), .window(1))
        }
    }

    func testWorkspaceHintsUseXAndADigitAfterSingleKeysRunOut() {
        config.persistentWorkspaces = .init("123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init))
        config.persistentWorkspaces.append(contentsOf: (10 ... 20).map(String.init))
        let state = WorkspaceOverviewState(workspaces: [
            workspace("1", windows: [1], isFocused: true),
            workspace("10", windows: [2]),
            workspace("11", windows: [3]),
            workspace("19", windows: [4]),
            workspace("20", windows: [5]),
        ])
        assertEquals(state.typeHint("1"), .workspace("1"))
        assertNil(state.typeHint("x"))
        assertEquals(state.typeHint("0"), .workspace("10"))
        assertNil(state.typeHint("x"))
        assertEquals(state.typeHint("1"), .workspace("11"))
        assertEquals(state.hints[.workspace("19")], "x9")
        assertEquals(state.hints[.workspace("20")], "xw10a")
        assertEquals(state.typeHint("s"), .window(1))
    }

    func testWindowsUseLastFreeLetterBeforeFallingBackToX() {
        let workspaces = workspaceOverviewHintAlphabet.dropFirst().enumerated().map { index, letter in
            workspace(String(letter), windows: [UInt32(index + 1)])
        }
        let state = WorkspaceOverviewState(workspaces: workspaces)
        assertEquals(state.typeHint("s"), .window(1))
        assertNil(state.typeHint("x"))
        assertEquals(state.typeHint("s"), .window(2))
    }

    func testTypingAHintOpensItsTarget() {
        let state = WorkspaceOverviewState(workspaces: [
            workspace("1", windows: Array(10 ..< 20), isFocused: true),
            workspace("2", windows: [20, 21, 22, 23, 24]),
        ])
        // Workspaces come first
        assertEquals(state.hints[.workspace("1")], "1")
        assertEquals(state.hints[.workspace("2")], "2")
        assertEquals(state.typeHint("2"), .workspace("2"))

        // 15 windows, so s is a prefix
        let target = state.hints.first { $0.value == "sa" }?.key
        assertNil(state.typeHint("s"))
        assertEquals(state.typedHint, "s")
        assertNil(state.typeHint("y")) // leads nowhere, ignored
        assertEquals(state.typedHint, "s")
        state.deleteHintLetter()
        assertEquals(state.typedHint, "")
        assertNil(state.typeHint("s"))
        assertEquals(state.typeHint("a"), target)
        assertEquals(state.typedHint, "")
    }

    func testMovingTheSelectionDropsAHalfTypedHint() {
        let state = WorkspaceOverviewState(workspaces: [workspace("1", windows: Array(10 ..< 30), isFocused: true)])
        assertNil(state.typeHint("s"))
        state.move(.down)
        assertEquals(state.typedHint, "")
    }

    func testConfiguredShortcutIsReadFromEveryMode() {
        let overview = HotkeyBinding(.option, .o, [parseCommand("workspace-overview").cmdOrDie])
        let alias = HotkeyBinding([.control, .option, .shift, .command], .a, [parseCommand("mission-control").cmdOrDie])
        let other = HotkeyBinding(.option, .w, [parseCommand("workspace 1").cmdOrDie])
        config.modes = [
            mainModeId: Mode(bindings: Dictionary(uniqueKeysWithValues: [overview, other].map { ($0.descriptionWithKeyCode, $0) })),
            "service": Mode(bindings: [alias.descriptionWithKeyCode: alias]),
        ]

        assertTrue(isWorkspaceOverviewShortcut(keyCode: 31, modifiers: .option, config)) // o
        // Arrow and function keys carry extra flags that aren't part of the binding
        assertTrue(isWorkspaceOverviewShortcut(keyCode: 31, modifiers: [.option, .numericPad, .function], config))
        assertTrue(isWorkspaceOverviewShortcut(keyCode: 0, modifiers: [.control, .option, .shift, .command], config)) // a
        XCTAssertFalse(isWorkspaceOverviewShortcut(keyCode: 31, modifiers: [.option, .shift], config))
        XCTAssertFalse(isWorkspaceOverviewShortcut(keyCode: 13, modifiers: .option, config)) // w runs another command
        XCTAssertFalse(isWorkspaceOverviewShortcut(keyCode: 0, modifiers: [], config))
    }

    // MARK: Titles and layout

    func testCanceledTitleReadCannotOverwriteReopenedOverviewCache() async {
        var pending: CheckedContinuation<String?, Never>?
        var cache: [UInt32: String] = [:]
        let closed = WorkspaceOverviewState(workspaces: [workspace("1", windows: [10], isFocused: true)])
        let oldRead = Task {
            await closed.refreshWindowTitles(readTitle: { _ in
                await withCheckedContinuation { pending = $0 }
            }) { id, title in cache[id] = title }
        }
        while pending == nil { await Task.yield() }
        oldRead.cancel()
        let reopened = WorkspaceOverviewState(workspaces: [workspace("1", windows: [10], isFocused: true)])
        await reopened.refreshWindowTitles(readTitle: { _ in "Current title" }) { id, title in cache[id] = title }
        pending?.resume(returning: "Stale title")
        await oldRead.value
        assertEquals(cache[10], "Current title")
        assertEquals(reopened.workspaces[0].windows[0].title, "Current title")
        assertEquals(closed.workspaces[0].windows[0].title, "")
    }

    func testWindowTitleFallsBackToTheAppName() {
        let state = WorkspaceOverviewState(workspaces: [workspace("1", windows: [10, 11], isFocused: true)])
        assertEquals(state.workspaces[0].windows.map(\.displayTitle), ["App 10", "App 11"])

        state.setTitle("Inbox", forWindow: 11)
        assertEquals(state.workspaces[0].windows.map(\.displayTitle), ["App 10", "Inbox"])
    }

    func testGridFitsAsManyTilesAsTheScreenAllows() {
        assertEquals(WorkspaceOverviewLayout.gridColumns(availableWidth: 1728), 6)
        assertEquals(WorkspaceOverviewLayout.tileWidth(availableWidth: 1728, columns: 6), 261)
        // A lone column never grows past the largest tile
        assertEquals(WorkspaceOverviewLayout.gridColumns(availableWidth: 400), 1)
        assertEquals(WorkspaceOverviewLayout.tileWidth(availableWidth: 600, columns: 1), 350)
        assertEquals(WorkspaceOverviewLayout.gridColumns(availableWidth: 0), 1)
    }

    private func workspace(_ name: String, windows: [UInt32], isFocused: Bool = false, monitorId: Int = 1) -> OverviewWorkspace {
        OverviewWorkspace(
            name: name,
            isFocused: isFocused,
            windows: windows.map { OverviewWindow(id: $0, appName: "App \($0)", title: "", icon: nil) },
            monitorId: monitorId,
        )
    }
}
