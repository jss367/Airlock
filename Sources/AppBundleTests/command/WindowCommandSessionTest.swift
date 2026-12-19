@testable import AppBundle
import AppKit
import Common
import XCTest

@MainActor
final class WindowCommandSessionTest: XCTestCase {
    override func setUp() async throws {
        setUpWorkspacesForTests()
        config.enableWindowManagement = true
        config.focusFlash.enabled = false
        config.quickSwitcher.enabled = false
        appForTests = nil
    }

    override func tearDown() async throws {
        resetFocusCacheForTests()
        appForTests = nil
    }

    // Run command dispatch and layout with the test app, without connecting to a live socket.
    private func dispatch(_ text: String) async throws -> ServerAnswer {
        defer { focusEvents.cancelRefresh() }
        let command = parseCommand(text).cmdOrDie
        let request = ClientRequest(args: text.split(separator: " ").map(String.init), stdin: "", windowId: nil, workspace: nil)
        return try await runSocketCommandSession(command, request: request, admission: XCTUnwrap(socketCommandAdmission(command)))
    }

    func testGlobalAppCycleFromEmptyWorkspace() async throws {
        config.appSwitchingScope = .all
        config.multiMonitor.appSwitchingScope = .all
        let window = TestWindow.new(id: 22, parent: Workspace.get(byName: "Work").rootTilingContainer)
        XCTAssertNil(focus.windowOrNil)
        XCTAssertEqual(appSwitchingWindows(scope: config.activeAppSwitchingScope, focusedWorkspace: focus.workspace), [window])
        let result = try await dispatch("focus app-next")
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertTrue(focus.windowOrNil === window)
    }

    func testEmptyWorkspaceCanCycleToSharedAppsOnlyWhenInScope() async throws {
        let remote = TestWindow.new(id: 1, parent: Workspace.get(byName: "Chat"))
        for action in ["focus app-next", "focus app-prev", "focus same-app-next"] {
            let result = try await dispatch(action)
            XCTAssertNotEqual(result.exitCode, 0, action)
            XCTAssertNil(focus.windowOrNil)
        }
        config.sharedWorkspaces = ["Chat"]
        let sameApp = try await dispatch("focus same-app-prev")
        XCTAssertNotEqual(sameApp.exitCode, 0)
        let previous = try await dispatch("focus app-prev")
        XCTAssertEqual(previous.exitCode, 0)
        XCTAssertTrue(focus.windowOrNil === remote)
    }

    func testRepeatedFullscreenKeepsUndo() async throws {
        let window = TestWindow.new(id: 34, parent: focus.workspace.rootTilingContainer)
        XCTAssertTrue(window.focusWindow())
        window.nativeFocus()
        for _ in 0 ..< 2 {
            let result = try await dispatch("fullscreen on")
            XCTAssertEqual(result.exitCode, 0)
            XCTAssertTrue(window.isFullscreen)
        }
        let undo = try await dispatch("undo-window-action")
        XCTAssertEqual(undo.exitCode, 0)
        XCTAssertFalse(window.isFullscreen)
    }

    func testTilingStopsWhenWindowClosesDuringSizeQuery() async throws {
        let window = TestWindow.new(id: 1, parent: focus.workspace)
        XCTAssertTrue(window.focusWindow())
        window.nativeFocus()
        window.sizeQueryForTests = { [unowned window] in
            await Task.yield()
            window.closeAxWindow()
            return nil
        }
        let result = try await dispatch("layout tiling")
        XCTAssertNotEqual(result.exitCode, 0)
        XCTAssertFalse(window.isBound)
    }

    func testWindowMovedDuringSizeQueryStaysOnNewWorkspace() async throws {
        let window = TestWindow.new(id: 1, parent: focus.workspace)
        XCTAssertTrue(window.focusWindow())
        window.nativeFocus()
        window.sizeQueryForTests = { [unowned window] in
            window.bindAsFloatingWindow(to: Workspace.get(byName: "Elsewhere"))
            return CGSize(width: 500, height: 400)
        }
        let result = try await dispatch("layout tiling")
        XCTAssertNotEqual(result.exitCode, 0)
        XCTAssertTrue(window.isFloating)
        XCTAssertEqual(window.nodeWorkspace?.name, "Elsewhere")
        XCTAssertNil(window.lastFloatingSize)
    }

    func testUndoExitingFullscreenOnFirstTile() async throws {
        let ws = focus.workspace
        let first = TestWindow.new(id: 1, parent: ws.rootTilingContainer)
        TestWindow.new(id: 2, parent: ws.rootTilingContainer)
        XCTAssertTrue(first.focusWindow())
        first.nativeFocus()
        for action in ["fullscreen on", "fullscreen off", "undo-window-action"] {
            let result = try await dispatch(action)
            XCTAssertEqual(result.exitCode, 0)
            XCTAssertTrue(focus.windowOrNil === first)
            XCTAssertEqual(first.isFullscreen, action != "fullscreen off", action)
        }
    }

    func testFocusBackAndForthRejectsClosedWindowAndReusedId() async throws {
        let home = focus.workspace
        let previous = TestWindow.new(id: 1, parent: home.rootTilingContainer)
        TestWindow.new(id: 2, parent: home.rootTilingContainer)
        let other = Workspace.get(byName: "Other")
        let current = TestWindow.new(id: 3, parent: other.rootTilingContainer)
        XCTAssertTrue(previous.focusWindow())
        refreshModel()
        XCTAssertTrue(current.focusWindow())
        current.nativeFocus()
        refreshModel()
        prevFocusedWorkspaceDate = .distantPast
        XCTAssertFalse(closedWindowShouldMoveFocus(home))
        previous.closeAxWindow()
        refreshModel()
        XCTAssertTrue(focus.windowOrNil === current)
        let result = try await dispatch("focus-back-and-forth")
        XCTAssertNotEqual(result.exitCode, 0)
        XCTAssertTrue(focus.windowOrNil === current)

        TestWindow.new(id: previous.windowId, parent: home.rootTilingContainer)
        let reused = try await dispatch("focus-back-and-forth")
        XCTAssertNotEqual(reused.exitCode, 0)
        XCTAssertTrue(focus.windowOrNil === current)
    }

    func testFocusBackAndForthStillVisitsEmptyWorkspaceAndReturns() async throws {
        let empty = focus.workspace
        let other = TestWindow.new(id: 1, parent: Workspace.get(byName: "Other").rootTilingContainer)
        XCTAssertTrue(other.focusWindow())
        other.nativeFocus()
        refreshModel()
        let back = try await dispatch("focus-back-and-forth")
        XCTAssertEqual(back.exitCode, 0)
        XCTAssertEqual(focus.workspace.name, empty.name)
        XCTAssertNil(focus.windowOrNil)
        appForTests = nil
        let forward = try await dispatch("focus-back-and-forth")
        XCTAssertEqual(forward.exitCode, 0)
        XCTAssertTrue(focus.windowOrNil === other)
    }

    func testRepeatedBalanceKeepsUndoAcrossLayoutPasses() async throws {
        let root = focus.workspace.rootTilingContainer
        let first = TestWindow.new(id: 1, parent: root, adaptiveWeight: 400)
        TestWindow.new(id: 2, parent: root, adaptiveWeight: 200)
        XCTAssertTrue(first.focusWindow())
        first.nativeFocus()
        try await layoutWorkspaces()
        let before = try XCTUnwrap(getWeightOrNil(first))
        for _ in 0 ..< 2 {
            let result = try await dispatch("balance-sizes")
            XCTAssertEqual(result.exitCode, 0)
            XCTAssertNotEqual(getWeightOrNil(first), before)
        }
        let undo = try await dispatch("undo-window-action")
        XCTAssertEqual(undo.exitCode, 0)
        XCTAssertEqual(getWeightOrNil(first), before)
    }
}
