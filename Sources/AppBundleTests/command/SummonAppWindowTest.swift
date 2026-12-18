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

    func testSummonRaisesAfterLayoutAndRaisesAgainWhenAlreadyFocused() async throws {
        defer { focusEvents.cancelRefresh() }
        let destination = focus.workspace
        let previous = TestWindow.new(id: 1, parent: destination, app: .other)
        let window = TestWindow.new(id: 2, parent: Workspace.get(byName: "source"))
        XCTAssertTrue(previous.focusWindow())

        for attempt in 1 ... 2 {
            var laidOut = false
            window.duringGetAxRect = {
                XCTAssertEqual(window.raiseCount, attempt - 1)
                laidOut = true
            }
            try await runLightSession(.hotkeyBinding, .enabled, syncFocusBeforeBody: false) {
                XCTAssertTrue(summonAppWindow(window, to: destination, io: CmdIo(stdin: .emptyStdin)))
                XCTAssertEqual(window.raiseCount, attempt - 1)
            }
            window.duringGetAxRect = nil
            XCTAssertTrue(laidOut)
            XCTAssertTrue(window.nodeWorkspace === destination)
            XCTAssertTrue(TestApp.shared.focusedWindow === window)
            XCTAssertEqual(window.raiseCount, attempt)
        }
    }

    func testSummonDoesNotRaiseWhenAnotherCommandTakesFocus() async throws {
        defer { focusEvents.cancelRefresh() }
        let workspace = focus.workspace
        let summoned = TestWindow.new(id: 1, parent: workspace)
        let other = TestWindow.new(id: 2, parent: workspace)
        XCTAssertTrue(summoned.focusWindow())

        try await runLightSession(.hotkeyBinding, .enabled, syncFocusBeforeBody: false) {
            XCTAssertTrue(summonAppWindow(summoned, to: workspace, io: CmdIo(stdin: .emptyStdin)))
            XCTAssertTrue(other.focusWindow())
        }

        XCTAssertTrue(TestApp.shared.focusedWindow === other)
        XCTAssertEqual(summoned.raiseCount, 0)
        XCTAssertEqual(other.raiseCount, 0)
    }

    func testSummonDoesNotStealFocusBackAfterLayout() async throws {
        defer { focusEvents.cancelRefresh() }
        let workspace = focus.workspace
        let other = TestWindow.new(id: 1, parent: workspace)
        let summoned = TestWindow.new(id: 2, parent: Workspace.get(byName: "source"))
        XCTAssertTrue(other.focusWindow())
        summoned.duringGetAxRect = {
            XCTAssertTrue(other.focusWindow())
            other.nativeFocus()
        }

        try await runLightSession(.hotkeyBinding, .enabled, syncFocusBeforeBody: false) {
            XCTAssertTrue(summonAppWindow(summoned, to: workspace, io: CmdIo(stdin: .emptyStdin)))
        }

        XCTAssertTrue(focus.windowOrNil === other)
        XCTAssertTrue(TestApp.shared.focusedWindow === other)
        XCTAssertEqual(summoned.raiseCount, 0)
    }

    func testSummonUnhidesAndMovesHiddenAppAndRemembersSource() async throws {
        config.automaticallyUnhideMacosHiddenApps = false
        let destination = focus.workspace
        let source = Workspace.get(byName: "source")
        let window = TestWindow.new(id: 1, parent: source.rootTilingContainer)
        window.isMacosAppHiddenForTests = true
        try await normalizeLayoutReason()
        XCTAssertTrue(window.parent is MacosHiddenAppsWindowsContainer)
        let io = CmdIo(stdin: .emptyStdin)

        XCTAssertTrue(summonAppWindow(window, to: destination, io: io))
        try await normalizeLayoutReason()

        XCTAssertFalse(window.isMacosAppHidden)
        XCTAssertEqual(window.layoutReason, .standard)
        XCTAssertTrue(window.nodeWorkspace === destination)
        XCTAssertTrue(window.isFloating)
        XCTAssertTrue(focus.windowOrNil === window)
        XCTAssertEqual(window.summonOrigin?.workspaceName, source.name)
        XCTAssertEqual(window.summonOrigin?.floating, false)
        XCTAssertTrue(io.stderr.isEmpty)
    }

    func testSummonUnhidesAppAlreadyOnDestination() async throws {
        config.automaticallyUnhideMacosHiddenApps = false
        let workspace = focus.workspace
        let window = TestWindow.new(id: 1, parent: workspace)
        window.isMacosAppHiddenForTests = true
        try await normalizeLayoutReason()

        XCTAssertTrue(summonAppWindow(window, to: workspace, io: CmdIo(stdin: .emptyStdin)))

        XCTAssertFalse(window.isMacosAppHidden)
        XCTAssertEqual(window.layoutReason, .standard)
        XCTAssertTrue(window.isFloating)
        XCTAssertTrue(focus.windowOrNil === window)
        XCTAssertNil(window.summonOrigin)
    }

    func testUnmanagedSummonDoesNotUnhideAppOnAnotherWorkspace() async throws {
        config.automaticallyUnhideMacosHiddenApps = false
        let window = TestWindow.new(id: 1, parent: Workspace.get(byName: "source"))
        window.isMacosAppHiddenForTests = true
        try await normalizeLayoutReason()
        config.enableWindowManagement = false
        let parent = window.parent

        XCTAssertFalse(summonAppWindow(window, to: focus.workspace, io: CmdIo(stdin: .emptyStdin)))

        XCTAssertTrue(window.isMacosAppHidden)
        XCTAssertTrue(window.parent === parent)
    }

    func testHiddenAppCanBeSummonedBeforeHiddenContainerRefresh() {
        let destination = focus.workspace
        let window = TestWindow.new(id: 1, parent: Workspace.get(byName: "source"))
        window.isMacosAppHiddenForTests = true

        XCTAssertTrue(summonAppWindow(window, to: destination, io: CmdIo(stdin: .emptyStdin)))

        XCTAssertFalse(window.isMacosAppHidden)
        XCTAssertTrue(window.nodeWorkspace === destination)
        XCTAssertTrue(focus.windowOrNil === window)
    }

    func testSummonStillRejectsNativeFullscreenOnAnotherWorkspace() async throws {
        let source = Workspace.get(byName: "source")
        let window = TestWindow.new(id: 1, parent: source)
        window.isMacosFullscreenForTests = true
        try await normalizeLayoutReason()
        let parent = window.parent
        let io = CmdIo(stdin: .emptyStdin)

        XCTAssertFalse(summonAppWindow(window, to: focus.workspace, io: io))

        XCTAssertTrue(window.parent === parent)
        XCTAssertTrue(window.nodeWorkspace === source)
        XCTAssertTrue(io.stderr.joined().contains("native fullscreen"))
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
        XCTAssertEqual(summoned.raiseCount, 1)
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
        let action = summonAppAction(managedPids: [], workspace: focus.workspace, behavior: .newWindow)

        guard case .open = action else { return XCTFail("Expected .open, got \(action)") }
    }

    func testManagedAppWithoutWindowsIsOpened() {
        let action = summonAppAction(managedPids: [TestApp.shared.pid], workspace: focus.workspace)

        guard case .open = action else { return XCTFail("Expected .open, got \(action)") }
    }

    func testWindowOnCurrentWorkspaceIsPreferred() {
        let workspace = focus.workspace
        _ = TestWindow.new(id: 1, parent: Workspace.get(byName: "source").rootTilingContainer)
        let local = TestWindow.new(id: 2, parent: workspace.rootTilingContainer)

        let action = summonAppAction(managedPids: [TestApp.shared.pid], workspace: workspace, behavior: .newWindow)

        guard case .summon(let window, let destination) = action else { return XCTFail("Expected .summon, got \(action)") }
        XCTAssertTrue(window === local)
        XCTAssertTrue(destination === workspace)
    }

    func testCoveredWindowOnDisplayedWorkspaceIsRaisedInPlace() async throws {
        defer { focusEvents.cancelRefresh() }
        let here = focus.workspace
        let right = Workspace.get(byName: "11")
        let window = TestWindow.new(id: 1, parent: right.rootTilingContainer)
        let cover = TestWindow.new(id: 2, parent: right, app: .other)
        XCTAssertTrue(cover.focusWindow())
        let current = TestWindow.new(id: 3, parent: here, app: .other)
        XCTAssertTrue(current.focusWindow())
        XCTAssertTrue(SummonTestMonitor().setActiveWorkspace(right))
        defer { gcMonitors() }
        XCTAssertTrue(here.isVisible && right.isVisible)

        try await runLightSession(.hotkeyBinding, .enabled, syncFocusBeforeBody: false) {
            let action = summonAppAction(managedPids: [TestApp.shared.pid], workspace: here)
            guard case .summon(let selected, let destination) = action else { return XCTFail("Expected a window") }
            XCTAssertTrue(destination === right)
            XCTAssertTrue(summonAppWindow(selected, to: destination, io: CmdIo(stdin: .emptyStdin)))
        }

        XCTAssertTrue(focus.windowOrNil === window)
        XCTAssertTrue(window.parent === right.rootTilingContainer)
        XCTAssertNil(window.summonOrigin)
        XCTAssertEqual(window.raiseCount, 1)
    }

    func testDefaultPrefersLocalThenMostRecentDisplayedWindowOverNewerHiddenWindow() {
        let here = focus.workspace
        let right = Workspace.get(byName: "11")
        XCTAssertTrue(SummonTestMonitor().setActiveWorkspace(right))
        defer { gcMonitors() }
        TestWindow.new(id: 1, parent: right).focusRecency = 1
        let displayed = TestWindow.new(id: 2, parent: right)
        displayed.focusRecency = 2
        TestWindow.new(id: 3, parent: Workspace.get(byName: "hidden")).focusRecency = 3

        let action = summonAppAction(managedPids: [TestApp.shared.pid], workspace: here)
        guard case .summon(let selected, let destination) = action else { return XCTFail("Expected a window") }
        XCTAssertTrue(selected === displayed)
        XCTAssertTrue(destination === right)

        let local = TestWindow.new(id: 4, parent: here)
        let next = summonAppAction(managedPids: [TestApp.shared.pid], workspace: here)
        guard case .summon(let chosen, let target) = next else { return XCTFail("Expected a window") }
        XCTAssertTrue(chosen === local)
        XCTAssertTrue(target === here)
    }

    func testBringHereMovesWindowFromDisplayedWorkspaceAndRemembersOrigin() {
        let here = focus.workspace
        let right = Workspace.get(byName: "11")
        XCTAssertTrue(SummonTestMonitor().setActiveWorkspace(right))
        defer { gcMonitors() }
        let window = TestWindow.new(id: 1, parent: right.rootTilingContainer)

        let action = summonAppAction(managedPids: [TestApp.shared.pid], workspace: here, behavior: .bring)
        guard case .summon(let selected, let destination) = action else { return XCTFail("Expected a window") }
        XCTAssertTrue(summonAppWindow(selected, to: destination, io: CmdIo(stdin: .emptyStdin)))

        XCTAssertTrue(window.nodeWorkspace === here)
        XCTAssertTrue(focus.windowOrNil === window)
        XCTAssertEqual(window.summonOrigin?.workspaceName, right.name)
    }

    func testExplicitBehaviorAndAssignmentsOverrideDisplayedWorkspacePreference() {
        let here = focus.workspace
        let right = Workspace.get(byName: "11")
        XCTAssertTrue(SummonTestMonitor().setActiveWorkspace(right))
        defer { gcMonitors() }
        let window = TestWindow.new(id: 1, parent: right)
        let pids = Set([TestApp.shared.pid])

        let pinned = summonAppAction(managedPids: pids, workspace: here, assigned: true)
        guard case .summon(let pinnedWindow, let target) = pinned else { return XCTFail("Expected a window") }
        XCTAssertTrue(pinnedWindow === window)
        XCTAssertTrue(target === here)

        for behavior in [AppBehavior.newWindow, .project] {
            let action = summonAppAction(managedPids: pids, workspace: here, behavior: behavior)
            guard case .openNewWindow = action else { return XCTFail("Expected a new window") }
        }
        let hidden = Workspace.get(byName: "hidden")
        let recent = TestWindow.new(id: 2, parent: hidden)
        recent.focusRecency = 1
        let visit = summonAppAction(managedPids: pids, workspace: here, behavior: .visit)
        guard case .summon(let selected, let destination) = visit else { return XCTFail("Expected a visit") }
        XCTAssertTrue(selected === recent)
        XCTAssertTrue(destination === hidden)
    }

    func testWindowOnHiddenWorkspaceIsMovedByDefault() {
        let remote = TestWindow.new(id: 1, parent: Workspace.get(byName: "source").rootTilingContainer)

        let action = summonAppAction(managedPids: [TestApp.shared.pid], workspace: focus.workspace)

        guard case .summon(let window, let destination) = action else { return XCTFail("Expected .summon, got \(action)") }
        XCTAssertTrue(window === remote)
        XCTAssertTrue(destination === focus.workspace)
    }

    func testNewWindowIfAbsentOpensNewWindowWhenWindowsAreElsewhere() {
        _ = TestWindow.new(id: 1, parent: Workspace.get(byName: "source").rootTilingContainer)

        let action = summonAppAction(managedPids: [TestApp.shared.pid], workspace: focus.workspace, behavior: .newWindow)

        guard case .openNewWindow = action else { return XCTFail("Expected .openNewWindow, got \(action)") }
    }
}

private struct SummonTestMonitor: Monitor {
    let monitorAppKitNsScreenScreensId = 2
    let name = "Right"
    let rect = Rect(topLeftX: 1920, topLeftY: 0, width: 1920, height: 1080)
    var visibleRect: Rect { rect }
    var width: CGFloat { rect.width }
    var height: CGFloat { rect.height }
    let isMain = false
}
