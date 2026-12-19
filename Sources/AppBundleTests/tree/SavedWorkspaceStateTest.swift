@testable import AppBundle
import Common
import XCTest

@MainActor
final class SavedWorkspaceStateTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }
    override func tearDown() async throws { beginRestoringSavedWorkspaces(nil) }

    /// Workspace A tiles windows 1 and 2 in a nested container, next to window 3. Workspace B floats window 4
    private func makeWorld() -> (a: Workspace, b: Workspace) {
        let a = Workspace.get(byName: name + "_a")
        a.rootTilingContainer.apply {
            TilingContainer.newVTiles(parent: $0, adaptiveWeight: 2).apply {
                TestWindow.new(id: 1, parent: $0)
                TestWindow.new(id: 2, parent: $0)
            }
            TestWindow.new(id: 3, parent: $0)
        }
        let b = Workspace.get(byName: name + "_b")
        TestWindow.new(id: 4, parent: b)
        return (a, b)
    }

    func testStateSurvivesJsonRoundTrip() throws {
        _ = makeWorld()
        let state = SavedWorkspaceState.capture { _ in CGPoint(x: 0.25, y: 0.5) }

        let decoded = try JSONDecoder().decode(SavedWorkspaceState.self, from: JSONEncoder().encode(state))

        XCTAssertEqual(decoded, state)
        let b = try XCTUnwrap(state.workspaces.first { $0.name == name + "_b" })
        XCTAssertEqual(b.floating, [SavedWindow(id: 4, pid: TestApp.shared.pid, position: CGPoint(x: 0.25, y: 0.5))])
        let a = try XCTUnwrap(state.workspaces.first { $0.name == name + "_a" })
        XCTAssertEqual(a.tiling.allWindows.map(\.id), [1, 2, 3])
        XCTAssertEqual(a.tiling.children.count, 2)
    }

    func testInterruptedStartupKeepsLastCheckpointForNextLaunch() {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "workspace-state.json")
        let (a, b) = makeWorld()
        XCTAssertTrue(a.focusWorkspace())
        let state = SavedWorkspaceState.capture(floatingPosition: checkpointPosition)
        XCTAssertTrue(writeWorkspaceState(state, to: file))
        let startup = Workspace.get(byName: name + "_startup")
        let windows = a.allLeafWindowsRecursive + b.allLeafWindowsRecursive
        for window in windows {
            window.bind(to: startup.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
        }
        // Simulate a crash after reading the checkpoint but before finishing startup.
        loadSavedWorkspaceState(from: file)
        beginRestoringSavedWorkspaces(nil)
        loadSavedWorkspaceState(from: file)
        for window in windows {
            XCTAssertTrue(restoreSavedWorkspaceIfNeeded(newlyDetectedWindow: window))
        }
        XCTAssertTrue(finishRestoringSavedWorkspaces())
        XCTAssertEqual(SavedWorkspaceState.capture(floatingPosition: checkpointPosition), state)
    }

    func testCaptureSkipsEmptyWorkspaces() {
        _ = makeWorld()
        _ = Workspace.get(byName: name + "_empty")

        let state = SavedWorkspaceState.capture { _ in nil }

        XCTAssertFalse(state.workspaces.contains { $0.name == name + "_empty" })
    }

    func testWindowOpenedWhileAirlockWasOffStaysVisibleAfterStartup() async throws {
        config.focusFlash.enabled = false
        config.quickSwitcher.enabled = false
        defer {
            resetFocusCacheForTests()
            appForTests = nil
        }
        config.persistentWorkspaces = ["A", "Work"]
        let initial = Workspace.get(byName: "A")
        let saved = Workspace.get(byName: "Work")
        XCTAssertTrue(saved.focusWorkspace())
        let state = SavedWorkspaceState.capture(floatingPosition: checkpointPosition)
        XCTAssertTrue(initial.focusWorkspace())
        beginRestoringSavedWorkspaces(state)
        let firstSeen = TestWindow.new(id: 8, parent: mainMonitor.activeWorkspace.rootTilingContainer)
        XCTAssertFalse(restoreSavedWorkspaceIfNeeded(newlyDetectedWindow: firstSeen))
        firstSeen.remembersParkingForTests = true
        firstSeen.nativeFocus()
        try await runLightSession(.startup, .startup) {
            XCTAssertTrue(finishRestoringSavedWorkspaces())
        }
        XCTAssertTrue(focus.workspace === saved)
        XCTAssertTrue(firstSeen.nodeWorkspace === saved)
        XCTAssertTrue(firstSeen.parent === saved.rootTilingContainer)
        XCTAssertFalse(firstSeen.isHiddenInCorner)
    }

    func testNewWindowsUseEachDisplaysSavedWorkspaceUntilItsScreenIsRemoved() {
        let left = mainMonitor.rect.topLeftCorner
        let right = CGPoint(x: 1920, y: 0)
        let state = SavedWorkspaceState(
            workspaces: [],
            visibleWorkspaces: [
                SavedMonitor(topLeftCorner: left, visibleWorkspace: "Mail"),
                SavedMonitor(topLeftCorner: right, visibleWorkspace: "Work"),
            ],
            focusedWorkspace: "Work",
        )
        XCTAssertEqual(state.startupWorkspace(at: left, screens: [left, right])?.name, "Mail")
        XCTAssertEqual(state.startupWorkspace(at: right, screens: [left, right])?.name, "Work")
        XCTAssertEqual(state.startupWorkspace(at: left, screens: [left])?.name, "Work")
    }

    func testNewFloatingWindowsFollowStartupPlacementOnlyDuringRestoration() {
        let saved = focus.workspace
        let state = SavedWorkspaceState.capture(floatingPosition: checkpointPosition)
        let initial = Workspace.get(byName: "Initial")
        XCTAssertTrue(initial.focusWorkspace())
        beginRestoringSavedWorkspaces(state)
        let new = TestWindow.new(id: 10, parent: initial)
        // Normal detection rules must still run for this window and can move it elsewhere.
        XCTAssertFalse(restoreSavedWorkspaceIfNeeded(newlyDetectedWindow: new))
        XCTAssertTrue(new.parent === saved)
        let assigned = Workspace.get(byName: "Assigned")
        new.bindAsFloatingWindow(to: assigned)
        XCTAssertTrue(finishRestoringSavedWorkspaces())
        XCTAssertTrue(new.parent === assigned)

        XCTAssertTrue(assigned.focusWorkspace())
        let later = TestWindow.new(id: 11, parent: assigned)
        XCTAssertFalse(restoreSavedWorkspaceIfNeeded(newlyDetectedWindow: later))
        XCTAssertTrue(later.parent === assigned)
    }

    func testRestartPutsWindowsBackOnTheirWorkspaces() throws {
        let (a, b) = makeWorld()
        let state = SavedWorkspaceState.capture { _ in nil }
        let savedTiling = try XCTUnwrap(state.workspaces.first { $0.name == a.name }).tiling

        // A fresh start puts every window on the workspace that is showing
        let startup = Workspace.get(byName: name + "_startup")
        let windows = a.allLeafWindowsRecursive + b.allLeafWindowsRecursive
        for window in windows {
            window.bind(to: startup.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
        }

        beginRestoringSavedWorkspaces(state)
        for window in windows {
            XCTAssertTrue(restoreSavedWorkspaceIfNeeded(newlyDetectedWindow: window))
        }
        XCTAssertTrue(finishRestoringSavedWorkspaces())

        XCTAssertEqual(SavedContainer(a.rootTilingContainer), savedTiling)
        XCTAssertEqual(b.floatingWindows.map(\.windowId), [4])
        XCTAssertTrue(startup.allLeafWindowsRecursive.isEmpty)
        // The saved state applies once
        XCTAssertFalse(finishRestoringSavedWorkspaces())
    }

    /// Restarts with the windows of `makeWorld` and focuses window `focusedId` the way startup syncs the native focus
    private func restart(focusedId: UInt32) -> (a: Workspace, b: Workspace) {
        let (a, b) = makeWorld()
        var state = SavedWorkspaceState.capture { _ in nil }
        state.focusedWorkspace = a.name
        let startup = Workspace.get(byName: name + "_startup")
        let windows = a.allLeafWindowsRecursive + b.allLeafWindowsRecursive
        for window in windows {
            window.bind(to: startup.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
        }

        beginRestoringSavedWorkspaces(state)
        for window in windows {
            XCTAssertTrue(restoreSavedWorkspaceIfNeeded(newlyDetectedWindow: window))
        }
        _ = windows.first { $0.windowId == focusedId }?.focusWindow()
        XCTAssertTrue(finishRestoringSavedWorkspaces())
        return (a, b)
    }

    func testRestartKeepsTheFocusedWindow() {
        // Window 1 isn't the last tiled window restored
        let (a, _) = restart(focusedId: 1)

        XCTAssertEqual(focus.windowOrNil?.windowId, 1)
        XCTAssertTrue(focus.workspace === a)
    }

    func testRestartFocusesTheSavedWorkspaceWhenTheFocusedWindowIsElsewhere() {
        // Window 4 is on workspace B, but A was focused when Airlock quit
        let (a, _) = restart(focusedId: 4)

        XCTAssertTrue(focus.workspace === a)
        XCTAssertEqual(focus.windowOrNil?.windowId, 3)
    }

    func testFullscreenWindowComesBackAsItWasBeforeFullscreen() {
        let workspace = Workspace.get(byName: name + "_fullscreen")
        let tiled = TestWindow.new(id: 5, parent: workspace.macOsNativeFullscreenWindowsContainer)
        tiled.layoutReason = .macos(prevParentKind: .tilingContainer)
        let floated = TestWindow.new(id: 6, parent: workspace.macOsNativeFullscreenWindowsContainer)
        floated.layoutReason = .macos(prevParentKind: .workspace)
        let state = SavedWorkspaceState.capture { _ in nil }

        // A fresh start knows nothing of the windows' previous layout
        let startup = Workspace.get(byName: name + "_startup")
        for window in [tiled, floated] {
            window.layoutReason = .standard
            window.bind(to: startup.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
        }
        beginRestoringSavedWorkspaces(state)
        for window in [tiled, floated] {
            XCTAssertTrue(restoreSavedWorkspaceIfNeeded(newlyDetectedWindow: window))
        }
        XCTAssertTrue(finishRestoringSavedWorkspaces())

        XCTAssertEqual(workspace.rootTilingContainer.allLeafWindowsRecursive.map(\.windowId), [5])
        XCTAssertEqual(workspace.floatingWindows.map(\.windowId), [6])
    }

    func testFullscreenTiledWindowComesBackWithItsSiblingsWeight() {
        let workspace = Workspace.get(byName: name + "_fullscreenWeight")
        let root = workspace.rootTilingContainer
        let sibling = TestWindow.new(id: 8, parent: root)
        sibling.setWeight(root.orientation, 1000)
        let tiled = TestWindow.new(id: 9, parent: workspace.macOsNativeFullscreenWindowsContainer)
        tiled.layoutReason = .macos(prevParentKind: .tilingContainer)
        let state = SavedWorkspaceState.capture { _ in nil }

        let startup = Workspace.get(byName: name + "_startup")
        for window in [sibling, tiled] {
            window.layoutReason = .standard
            window.bind(to: startup.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
        }
        beginRestoringSavedWorkspaces(state)
        for window in [sibling, tiled] {
            XCTAssertTrue(restoreSavedWorkspaceIfNeeded(newlyDetectedWindow: window))
        }
        XCTAssertTrue(finishRestoringSavedWorkspaces())

        let restoredRoot = workspace.rootTilingContainer
        XCTAssertEqual(restoredRoot.allLeafWindowsRecursive.map(\.windowId), [8, 9])
        let orientation = restoredRoot.orientation
        XCTAssertEqual(sibling.getWeight(orientation), 1000)
        XCTAssertEqual(tiled.getWeight(orientation), 1000)
    }

    func testWindowFromAnotherProcessStaysWhereItIs() {
        let startup = Workspace.get(byName: name + "_startup")
        let window = TestWindow.new(id: 7, parent: startup.rootTilingContainer)
        // After a reboot, another app's window can have the same id
        let state = SavedWorkspaceState(
            workspaces: [SavedWorkspace(name: name + "_other", tiling: SavedContainer(children: [], layout: .tiles, orientation: .h, weight: 1), floating: [SavedWindow(id: 7, pid: TestApp.shared.pid + 1)])],
            visibleWorkspaces: [],
            focusedWorkspace: startup.name,
        )

        beginRestoringSavedWorkspaces(state)

        XCTAssertFalse(restoreSavedWorkspaceIfNeeded(newlyDetectedWindow: window))
        XCTAssertTrue(window.parent === startup.rootTilingContainer)
    }

    func testSavedTilingWindowMissingAtRestartLeavesTheRestInOrder() {
        let (a, _) = makeWorld()
        let state = SavedWorkspaceState.capture { _ in nil }
        // Window 2 closed while Airlock was off
        a.allLeafWindowsRecursive.first { $0.windowId == 2 }?.unbindFromParent()
        let startup = Workspace.get(byName: name + "_startup")
        let windows = a.allLeafWindowsRecursive
        for window in windows {
            window.bind(to: startup.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
        }

        beginRestoringSavedWorkspaces(state)
        for window in windows {
            _ = restoreSavedWorkspaceIfNeeded(newlyDetectedWindow: window)
        }
        _ = finishRestoringSavedWorkspaces()

        XCTAssertEqual(a.rootTilingContainer.allLeafWindowsRecursive.map(\.windowId), [1, 3])
    }
}
