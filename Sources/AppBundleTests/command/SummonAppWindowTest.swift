@testable import AppBundle
import Common
import XCTest

@MainActor
final class SummonAppWindowTest: XCTestCase {
    override func setUp() async throws {
        setUpWorkspacesForTests()
        summonedWindowRequest = nil
        config.quickSwitcher.enabled = false
        config.focusFlash.enabled = false
    }

    func testUnmanagedSummonRejectsCrossWorkspaceMoveWithoutChangingWindow() {
        config.enableWindowManagement = false
        let destination = focus.workspace
        let source = Workspace.get(byName: "source")
        let rect = Rect(topLeftX: 120, topLeftY: 140, width: 500, height: 300)
        let window = TestWindow.new(id: 1, parent: source.rootTilingContainer, rect: rect)
        let parent = window.parent
        let io = CmdIo(stdin: .emptyStdin)

        XCTAssertFalse(summonAppWindow(window, to: destination, io: io))

        XCTAssertTrue(io.stderr.joined().contains("requires window management"))
        XCTAssertTrue(window.parent === parent)
        XCTAssertTrue(window.nodeWorkspace === source)
        XCTAssertTrue(focus.workspace === destination)
        XCTAssertEqual(window._rect?.topLeftCorner, rect.topLeftCorner)
    }

    func testUnmanagedSummonCanFocusExistingWindowOnCurrentWorkspace() {
        config.enableWindowManagement = false
        let workspace = focus.workspace
        let first = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let chosen = TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        XCTAssertTrue(first.focusWindow())
        let parent = chosen.parent
        let io = CmdIo(stdin: .emptyStdin)

        XCTAssertTrue(summonAppWindow(chosen, to: workspace, io: io))

        XCTAssertTrue(io.stderr.isEmpty)
        XCTAssertTrue(chosen.parent === parent)
        XCTAssertTrue(focus.windowOrNil === chosen)
    }

    func testManagedSummonStillMovesAndFocusesExistingWindow() {
        let destination = focus.workspace
        let window = TestWindow.new(id: 1, parent: Workspace.get(byName: "source").rootTilingContainer)
        let io = CmdIo(stdin: .emptyStdin)

        XCTAssertTrue(summonAppWindow(window, to: destination, io: io))

        XCTAssertTrue(io.stderr.isEmpty)
        XCTAssertTrue(window.nodeWorkspace === destination)
        XCTAssertTrue(window.isFloating)
        XCTAssertTrue(focus.windowOrNil === window)
    }

    func testSummonedWindowIsFocusedWhenItAppears() {
        let workspace = focus.workspace
        let existing = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        XCTAssertTrue(existing.focusWindow())
        summonedWindowRequest = SummonedWindowRequest(pid: TestApp.shared.pid, workspace: workspace, deadline: .now + 5)
        let summoned = TestWindow.new(id: 2, parent: workspace.rootTilingContainer)

        focusIfSummonedWindow(summoned)

        XCTAssertTrue(focus.windowOrNil === summoned)
        XCTAssertTrue(TestApp.shared.focusedWindow === summoned)
        XCTAssertNil(summonedWindowRequest)
    }

    func testSummonedWindowRequestIgnoresOtherApps() {
        let workspace = focus.workspace
        let existing = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        XCTAssertTrue(existing.focusWindow())
        summonedWindowRequest = SummonedWindowRequest(pid: TestApp.shared.pid + 1, workspace: workspace, deadline: .now + 5)
        let other = TestWindow.new(id: 2, parent: workspace.rootTilingContainer)

        focusIfSummonedWindow(other)

        XCTAssertTrue(focus.windowOrNil === existing)
        XCTAssertNotNil(summonedWindowRequest)
    }

    func testExpiredSummonedWindowRequestIsDropped() {
        let workspace = focus.workspace
        let existing = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        XCTAssertTrue(existing.focusWindow())
        summonedWindowRequest = SummonedWindowRequest(pid: TestApp.shared.pid, workspace: workspace, deadline: .now - 1)
        let late = TestWindow.new(id: 2, parent: workspace.rootTilingContainer)

        focusIfSummonedWindow(late)

        XCTAssertTrue(focus.windowOrNil === existing)
        XCTAssertNil(summonedWindowRequest)
    }

    func testSummonedWindowIsNotFocusedAfterLeavingTheWorkspace() {
        let summonedFrom = focus.workspace
        let elsewhere = Workspace.get(byName: "elsewhere")
        XCTAssertTrue(elsewhere.focusWorkspace())
        summonedWindowRequest = SummonedWindowRequest(pid: TestApp.shared.pid, workspace: summonedFrom, deadline: .now + 5)
        let summoned = TestWindow.new(id: 1, parent: summonedFrom.rootTilingContainer)

        focusIfSummonedWindow(summoned)

        XCTAssertTrue(focus.workspace === elsewhere)
        XCTAssertNil(summonedWindowRequest)
    }

    func testAppWithoutManagedProcessIsOpenedEvenWithNewWindowIfAbsent() {
        // A running app that doesn't answer Accessibility has no managed process. Opening it must activate the
        // running copy, so the action can't be a new window, and the command never starts a second copy for it
        let action = summonAppAction(managedPids: [], newWindowIfAbsent: true, workspace: focus.workspace)

        guard case .open = action else { return XCTFail("Expected .open, got \(action)") }
    }

    func testManagedAppWithoutWindowsIsOpened() {
        let action = summonAppAction(managedPids: [TestApp.shared.pid], newWindowIfAbsent: false, workspace: focus.workspace)

        guard case .open = action else { return XCTFail("Expected .open, got \(action)") }
    }

    func testWindowOnCurrentWorkspaceIsPreferred() {
        let workspace = focus.workspace
        _ = TestWindow.new(id: 1, parent: Workspace.get(byName: "source").rootTilingContainer)
        let local = TestWindow.new(id: 2, parent: workspace.rootTilingContainer)

        let action = summonAppAction(managedPids: [TestApp.shared.pid], newWindowIfAbsent: true, workspace: workspace)

        guard case .summon(let window) = action else { return XCTFail("Expected .summon, got \(action)") }
        XCTAssertTrue(window === local)
    }

    func testWindowOnOtherWorkspaceIsMovedWithoutNewWindowIfAbsent() {
        let remote = TestWindow.new(id: 1, parent: Workspace.get(byName: "source").rootTilingContainer)

        let action = summonAppAction(managedPids: [TestApp.shared.pid], newWindowIfAbsent: false, workspace: focus.workspace)

        guard case .summon(let window) = action else { return XCTFail("Expected .summon, got \(action)") }
        XCTAssertTrue(window === remote)
    }

    func testNewWindowIfAbsentOpensNewWindowWhenWindowsAreElsewhere() {
        _ = TestWindow.new(id: 1, parent: Workspace.get(byName: "source").rootTilingContainer)

        let action = summonAppAction(managedPids: [TestApp.shared.pid], newWindowIfAbsent: true, workspace: focus.workspace)

        guard case .openNewWindow = action else { return XCTFail("Expected .openNewWindow, got \(action)") }
    }
}
