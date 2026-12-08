@testable import AppBundle
import AppKit
import Common
import XCTest

@MainActor
final class UnmanagedWindowsTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    func testRefreshLeavesWindowFrameAloneAndManagementCanResume() async throws {
        config.enableWindowManagement = false
        let rect = Rect(topLeftX: 100, topLeftY: 120, width: 600, height: 400)
        let window = TestWindow.new(id: 1, parent: focus.workspace.rootTilingContainer, rect: rect)
        XCTAssertTrue(window.focusWindow())

        try await layoutWorkspaces()
        assertEquals(window._rect?.topLeftCorner, rect.topLeftCorner)
        assertEquals(window._rect?.width, rect.width)
        assertEquals(window._rect?.height, rect.height)

        config.enableWindowManagement = true
        try await layoutWorkspaces()
        XCTAssertNotEqual(window._rect?.width, rect.width)
        XCTAssertNotEqual(window._rect?.height, rect.height)
    }

    func testNativePositionUpdatesWorkspaceWithoutMovingWindow() async throws {
        config.enableWindowManagement = false
        let visibleWorkspace = mainMonitor.activeWorkspace
        let oldWorkspace = Workspace.get(byName: "old")
        let rect = Rect(topLeftX: 100, topLeftY: 120, width: 600, height: 400)
        let window = TestWindow.new(id: 1, parent: oldWorkspace.rootTilingContainer, rect: rect)

        try await syncUnmanagedWindow(window)

        XCTAssertTrue(window.nodeWorkspace === visibleWorkspace)
        XCTAssertFalse(window.isFloating)
        assertEquals(window._rect?.topLeftCorner, rect.topLeftCorner)
        assertEquals(window._rect?.width, rect.width)
        assertEquals(window._rect?.height, rect.height)
    }

    func testNativeRebindInvalidatesClosedWindowSnapshot() async throws {
        resetClosedWindowsCache()
        defer { resetClosedWindowsCache() }
        config.enableWindowManagement = false
        let visibleWorkspace = mainMonitor.activeWorkspace
        let oldWorkspace = Workspace.get(byName: "old")
        let window = TestWindow.new(id: 1, parent: oldWorkspace,
                                    rect: Rect(topLeftX: 100, topLeftY: 120, width: 600, height: 400))
        let closedWindow = TestWindow.new(id: 2, parent: oldWorkspace)
        cacheClosedWindowIfNeeded()
        closedWindow.closeAxWindow()

        try await syncUnmanagedWindow(window)
        config.enableWindowManagement = true
        let reopenedWindow = TestWindow.new(id: 2, parent: visibleWorkspace)
        let restored = try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: reopenedWindow)

        XCTAssertFalse(restored)
        XCTAssertTrue(window.nodeWorkspace === visibleWorkspace)
        XCTAssertTrue(reopenedWindow.nodeWorkspace === visibleWorkspace)
    }

    // Regression: a window closed (and garbage-collected by a refresh) while its frame was being queried was bound
    // back into the tree, where it stayed as a ghost
    func testWindowClosedDuringQueryIsNotRebound() async throws {
        config.enableWindowManagement = false
        let window = TestWindow.new(id: 1, parent: Workspace.get(byName: "old").rootTilingContainer,
                                    rect: Rect(topLeftX: 100, topLeftY: 120, width: 600, height: 400))
        window.duringGetAxRect = { [unowned window] in window.closeAxWindow() }

        try await syncUnmanagedWindow(window)

        XCTAssertFalse(window.isBound)
        XCTAssertFalse(mainMonitor.activeWorkspace.allLeafWindowsRecursive.contains(window))
    }

    func testFloatingWindowStaysFloating() async throws {
        let visibleWorkspace = mainMonitor.activeWorkspace
        let window = TestWindow.new(id: 1, parent: Workspace.get(byName: "old"),
                                    rect: Rect(topLeftX: 100, topLeftY: 120, width: 600, height: 400))
        try await syncUnmanagedWindow(window)
        XCTAssertTrue(window.nodeWorkspace === visibleWorkspace)
        XCTAssertTrue(window.isFloating)
    }

    func testUnmanagedFocusIsNotBlockedAcrossWorkspaces() {
        config.enableWindowManagement = false
        config.preventFocusStealing = .always
        let window = TestWindow.new(id: 1, parent: Workspace.get(byName: "other").rootTilingContainer)
        XCTAssertTrue(shouldAllowFocusChange(to: window))
        XCTAssertTrue(updateFocusCache(window))
        assertEquals(focus.windowOrNil?.windowId, window.windowId)
    }

    func testRelativePositionOnAnotherMonitor() {
        let source = Rect(topLeftX: 0, topLeftY: 25, width: 2000, height: 1000)
        let destination = Rect(topLeftX: -1000, topLeftY: -475, width: 1000, height: 500)
        let window = Rect(topLeftX: 200, topLeftY: 125, width: 300, height: 200)
        assertEquals(windowPositionOnMonitor(window, from: source, to: destination), CGPoint(x: -900, y: -425))
    }

    func testSmallerMonitorClampsWindowPosition() {
        let source = Rect(topLeftX: 0, topLeftY: 0, width: 2000, height: 1000)
        let destination = Rect(topLeftX: 2000, topLeftY: 0, width: 1000, height: 500)
        let window = Rect(topLeftX: 1600, topLeftY: 800, width: 600, height: 400)
        assertEquals(windowPositionOnMonitor(window, from: source, to: destination), CGPoint(x: 2400, y: 100))
        let oversized = Rect(topLeftX: 100, topLeftY: 100, width: 1500, height: 800)
        assertEquals(windowPositionOnMonitor(oversized, from: source, to: destination), CGPoint(x: 2000, y: 0))
    }

    func testPauseBringsBackFloatingWindowLeftInCorner() async throws {
        let original = sessionCoordinator.isEnabled
        defer { sessionCoordinator.setEnabled(original) }
        sessionCoordinator.setEnabled(false)
        // Where hideInCorner leaves a window, although this Airlock process never hid it
        let stranded = TestWindow.new(id: 1, parent: focus.workspace, rect: Rect(topLeftX: 1919, topLeftY: 1079, width: 800, height: 600))
        let onScreen = Rect(topLeftX: 100, topLeftY: 120, width: 600, height: 400)
        let visible = TestWindow.new(id: 2, parent: focus.workspace, rect: onScreen)

        try await layoutWorkspaces()

        assertEquals(stranded._rect, Rect(topLeftX: 1120, topLeftY: 480, width: 800, height: 600))
        assertEquals(visible._rect, onScreen)
    }

    func testWindowShowingAGrabbableSliverStaysPut() {
        let monitor = Rect(topLeftX: 0, topLeftY: 0, width: 1920, height: 1080)
        let partlyOffRight = Rect(topLeftX: 1870, topLeftY: 200, width: 800, height: 600)
        assertEquals(strandedWindowTopLeftOnScreen(partlyOffRight, monitors: [monitor]), nil)
    }

    func testStrandedWindowGoesToNearestCornerOfTheMonitorShowingIt() {
        let left = Rect(topLeftX: 0, topLeftY: 0, width: 1920, height: 700)
        let right = Rect(topLeftX: 1920, topLeftY: 0, width: 1000, height: 800)
        // The bottom-left hiding corner of the right monitor leaves a one-point sliver on it
        let window = Rect(topLeftX: 1921 - 800, topLeftY: 799, width: 800, height: 600)
        assertEquals(strandedWindowTopLeftOnScreen(window, monitors: [left, right]), CGPoint(x: 1920, y: 200))
        let offEverything = Rect(topLeftX: 5000, topLeftY: 300, width: 400, height: 300)
        assertEquals(strandedWindowTopLeftOnScreen(offEverything, monitors: [left, right]), CGPoint(x: 2520, y: 300))
    }

    func testMoveNodeToWorkspaceFailsInsteadOfBeingUndone() async throws {
        config.enableWindowManagement = false
        let workspace = focus.workspace
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer,
                                    rect: Rect(topLeftX: 100, topLeftY: 120, width: 600, height: 400))
        XCTAssertTrue(window.focusWindow())

        for command in ["move-node-to-workspace b", "move-node-to-workspace --focus-follows-window b"] {
            let result = try await parseCommand(command).cmdOrDie.run(.defaultEnv, .emptyStdin)
            assertEquals(result.exitCode, 1)
            XCTAssertTrue(result.stderr.joined().contains("requires window management"), "\(result.stderr)")
            XCTAssertTrue(window.nodeWorkspace === workspace)
            XCTAssertTrue(focus.workspace === workspace)
        }
    }

    func testSwitchingToHiddenWorkspaceFailsInsteadOfPullingWindowsIntoIt() async throws {
        config.enableWindowManagement = false
        config.persistentWorkspaces = ["z"] // Gives `workspace next` a hidden workspace to switch to
        Workspace.garbageCollectUnusedWorkspaces()
        let workspace = focus.workspace
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer,
                                    rect: Rect(topLeftX: 100, topLeftY: 120, width: 600, height: 400))
        XCTAssertTrue(window.focusWindow())

        for command in ["workspace b", "workspace next", "summon-workspace b"] {
            let result = try await parseCommand(command).cmdOrDie.run(.defaultEnv, .emptyStdin)
            try await layoutWorkspaces()
            assertEquals(result.exitCode, 1)
            XCTAssertTrue(result.stderr.joined().contains("requires window management"), "\(command): \(result.stderr)")
            XCTAssertTrue(mainMonitor.activeWorkspace === workspace, command)
            XCTAssertTrue(window.nodeWorkspace === workspace, command)
        }
    }

    func testWorkspaceBackAndForthFailsForHiddenWorkspace() async throws {
        let workspace = focus.workspace
        XCTAssertTrue(Workspace.get(byName: "b").focusWorkspace())
        XCTAssertTrue(workspace.focusWorkspace())
        config.enableWindowManagement = false

        let result = try await parseCommand("workspace-back-and-forth").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(result.exitCode, 1)
        XCTAssertTrue(focus.workspace === workspace)
    }

    func testSameMonitorCommandDoesNotResizeUnmanagedWindow() async throws {
        config.enableWindowManagement = false
        let rect = Rect(topLeftX: 120, topLeftY: 140, width: 500, height: 300)
        let window = TestWindow.new(id: 1, parent: focus.workspace.rootTilingContainer, rect: rect)
        XCTAssertTrue(window.focusWindow())
        let result = try await MoveNodeToMonitorCommand(args: MoveNodeToMonitorCmdArgs(target: .patterns([.main])))
            .run(.defaultEnv, .emptyStdin)
        assertEquals(result.exitCode, 0)
        assertEquals(window._rect?.topLeftCorner, rect.topLeftCorner)
        assertEquals(window._rect?.width, rect.width)
        assertEquals(window._rect?.height, rect.height)
    }

    func testSameMonitorCommandFailsIfWindowClosesDuringInitialFrameQuery() async throws {
        config.enableWindowManagement = false
        let window = TestWindow.new(id: 1, parent: focus.workspace.rootTilingContainer,
                                    rect: Rect(topLeftX: 120, topLeftY: 140, width: 500, height: 300))
        XCTAssertTrue(window.focusWindow())
        window.duringGetAxRect = { [unowned window] in window.closeAxWindow() }
        let result = try await MoveNodeToMonitorCommand(args: MoveNodeToMonitorCmdArgs(target: .patterns([.main])))
            .run(.defaultEnv, .emptyStdin)
        assertEquals(result.exitCode, 1)
        XCTAssertTrue(result.stderr.joined().contains("was closed while moving it"))
        XCTAssertFalse(window.isBound)
        XCTAssertFalse(mainMonitor.activeWorkspace.allLeafWindowsRecursive.contains(window))
    }
}
