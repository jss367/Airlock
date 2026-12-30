@testable import AppBundle
import Common
import Foundation
import XCTest

/// What Airlock's own code writes to the event log. Same layout as `FocusStealingPreventionTest`:
/// window 1 focused on workspace "focused", window 2 next to it, window 3 on workspace "other".
@MainActor
final class EventLogCallSiteTest: XCTestCase {
    private var fixture: EventLogFixture!
    private var writer: EventLogWriter!
    private var current: Window!
    private var otherWorkspace: Window!

    override func setUp() async throws {
        setUpWorkspacesForTests()
        let focused = Workspace.get(byName: "focused").rootTilingContainer
        current = TestWindow.new(id: 1, parent: focused)
        _ = TestWindow.new(id: 2, parent: focused)
        otherWorkspace = TestWindow.new(id: 3, parent: Workspace.get(byName: "other").rootTilingContainer, app: .other)
        check(current.focusWindow())
        _ = updateFocusCache(current)
        fixture = EventLogFixture()
        writer = fixture.makeWriter()
        installEventLogForTests(writer)
    }

    override func tearDown() async throws {
        installEventLogForTests(nil)
        sessionCoordinator.setEnabled(true)
        fixture.remove()
    }

    private func flushedRecords(_ event: String) -> [[String: Any]] {
        writer.drain()
        return fixture.records(event)
    }

    func testTestsDontStartTheRealLog() {
        installEventLogForTests(nil)
        startEventLog()
        XCTAssertNil(eventLog)
    }

    func testServerEventsMatchTheSubscribeEncoding() throws {
        let events: [ServerEvent] = [
            .focusChanged(windowId: 1, workspace: "focused", trigger: "ax(AXFocusedWindowChanged)"),
            .focusedMonitorChanged(workspace: "focused", monitorId_oneBased: 1, trigger: "startup"),
            .workspaceChanged(workspace: "other", prevWorkspace: "focused", trigger: "cli"),
            .modeChanged(mode: "main"),
            .windowDetected(windowId: 3, workspace: "other", appBundleId: "com.example", appName: "Example"),
            .bindingTriggered(mode: "main", binding: "ctrl-option-1"),
        ]
        for event in events { broadcastEvent(event) }
        writer.drain()
        let logged = fixture.records
        XCTAssertEqual(logged.count, events.count)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        for (event, record) in zip(events, logged) {
            let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(event)) as? [String: Any])
            var fields = record
            XCTAssertEqual(fields.removeValue(forKey: "airlockPid") as? Int, 4242)
            XCTAssertNotNil(fields.removeValue(forKey: "ts"))
            XCTAssertEqual(NSDictionary(dictionary: fields), NSDictionary(dictionary: wire))
        }
    }

    func testCrossWorkspaceBlockNamesBothWindowsAndTheRestoreTarget() throws {
        _ = updateFocusCache(otherWorkspace)
        let block = try XCTUnwrap(flushedRecords("focus-blocked").singleOrNil())
        XCTAssertEqual(block["reason"] as? String, "prevent-focus-stealing")
        XCTAssertEqual(block["mode"] as? String, "cross-workspace")
        XCTAssertEqual(block["rejectedWindowId"] as? Int, 3)
        XCTAssertEqual(block["rejectedAppBundleId"] as? String, "dev.airlock.other-test-app")
        XCTAssertEqual(block["rejectedWorkspace"] as? String, "other")
        XCTAssertEqual(block["previousWindowId"] as? Int, 1)
        XCTAssertEqual(block["previousWorkspace"] as? String, "focused")
        XCTAssertEqual(block["restoreAction"] as? String, "window")
        XCTAssertEqual(block["restoreTargetWindowId"] as? Int, 1)
        XCTAssertNil(block["title"])
        XCTAssertNil(block["graceActive"])
    }

    /// The mode alone doesn't explain this block: `off` blocks nothing
    func testRefusedWorkspaceLoopHopSaysSoAndKeepsTheMode() throws {
        config.preventFocusStealing = .off
        let elsewhere = TestWindow.new(id: 4, parent: Workspace.get(byName: "third").rootTilingContainer)
        _ = updateFocusCache(elsewhere)
        let block = try XCTUnwrap(flushedRecords("focus-blocked").singleOrNil())
        XCTAssertEqual(block["reason"] as? String, "workspace-loop")
        XCTAssertEqual(block["mode"] as? String, "off")
        XCTAssertEqual(block["rejectedWindowId"] as? Int, 4)
        XCTAssertEqual(block["rejectedWorkspace"] as? String, "third")
        XCTAssertEqual(block["previousWindowId"] as? Int, 1)
        XCTAssertEqual(block["restoreAction"] as? String, "window")
        XCTAssertEqual(block["restoreTargetWindowId"] as? Int, 1)
    }

    func testRefusedWorkspaceLoopHopLogsWhatTheAppSaysAboutItsWindows() async throws {
        config.preventFocusStealing = .off
        let elsewhere = TestWindow.new(id: 4, parent: Workspace.get(byName: "third").rootTilingContainer)
        (elsewhere as! TestWindow).remembersParkingForTests = true
        try await elsewhere.hideInCorner(.bottomLeftCorner)
        TestApp.shared.axStateForTests = AxAppState(
            isActive: true,
            isHidden: false,
            frontmostAppBundleId: "dev.airlock.test-app",
            focusedWindowId: 4,
            mainWindowId: 1,
            windows: [
                AxWindowState(
                    windowId: 4,
                    subrole: "AXStandardWindow",
                    topLeft: CGPoint(x: -1919.6, y: 1079.4),
                    size: CGSize(width: 800, height: 600),
                    isMain: false,
                    isMinimized: false,
                    isFullscreen: false,
                    isModal: false,
                    sheetCount: 1,
                ),
                AxWindowState(windowId: 99, subrole: "AXDialog"),
            ],
            captureMs: 12,
        )
        defer { TestApp.shared.axStateForTests = nil }

        _ = updateFocusCache(elsewhere)
        XCTAssertEqual(flushedRecords("focus-blocked").count, 1)
        let state = try XCTUnwrap(fixture.records("app-window-state").singleOrNil())
        XCTAssertEqual(state["cause"] as? String, "workspace-loop")
        XCTAssertEqual(state["appBundleId"] as? String, "dev.airlock.test-app")
        XCTAssertEqual(state["rejectedWindowId"] as? Int, 4)
        XCTAssertEqual(state["appIsActive"] as? Bool, true)
        XCTAssertEqual(state["focusedWindowId"] as? Int, 4)
        XCTAssertEqual(state["mainWindowId"] as? Int, 1)
        XCTAssertEqual(state["captureMs"] as? Int, 12)
        let windows = try XCTUnwrap(state["windows"] as? [[String: Any]])
        XCTAssertEqual(windows.count, 2)
        XCTAssertEqual(windows[0]["windowId"] as? Int, 4)
        XCTAssertEqual(windows[0]["workspace"] as? String, "third")
        XCTAssertEqual(windows[0]["parked"] as? Bool, true)
        XCTAssertEqual(windows[0]["subrole"] as? String, "AXStandardWindow")
        XCTAssertEqual(windows[0]["x"] as? Int, -1920)
        XCTAssertEqual(windows[0]["y"] as? Int, 1079)
        XCTAssertEqual(windows[0]["width"] as? Int, 800)
        XCTAssertEqual(windows[0]["isMain"] as? Bool, false)
        XCTAssertEqual(windows[0]["sheetCount"] as? Int, 1)
        // A window Airlock doesn't manage has no workspace, and what the app didn't answer is left out
        XCTAssertEqual(windows[1]["windowId"] as? Int, 99)
        XCTAssertEqual(windows[1]["subrole"] as? String, "AXDialog")
        XCTAssertNil(windows[1]["workspace"])
        XCTAssertNil(windows[1]["parked"])
        XCTAssertNil(windows[1]["x"])
    }

    func testFocusLogOmitsOnlyGeometryThatCannotBeRepresented() throws {
        TestApp.shared.axStateForTests = AxAppState(
            isActive: true, isHidden: false, frontmostAppBundleId: nil,
            focusedWindowId: 1, mainWindowId: 1,
            windows: [
                AxWindowState(windowId: 1, topLeft: CGPoint(x: CGFloat.nan, y: 12.6), size: CGSize(width: CGFloat.infinity, height: 500)),
                AxWindowState(windowId: 2, topLeft: CGPoint(x: -10, y: -CGFloat.infinity), size: CGSize(width: 600, height: CGFloat.greatestFiniteMagnitude)),
            ],
            captureMs: 1,
        )
        defer { TestApp.shared.axStateForTests = nil }

        logAppWindowState(of: current, cause: .workspaceLoop)

        let record = try XCTUnwrap(flushedRecords("app-window-state").singleOrNil())
        let windows = try XCTUnwrap(record["windows"] as? [[String: Any]])
        XCTAssertEqual(windows.count, 2)
        XCTAssertNil(windows[0]["x"])
        XCTAssertEqual(windows[0]["y"] as? Int, 13)
        XCTAssertNil(windows[0]["width"])
        XCTAssertEqual(windows[0]["height"] as? Int, 500)
        XCTAssertEqual(windows[1]["x"] as? Int, -10)
        XCTAssertNil(windows[1]["y"])
        XCTAssertEqual(windows[1]["width"] as? Int, 600)
        XCTAssertNil(windows[1]["height"])
    }

    /// The snapshot is for loop hops. A block that the mode makes on its own doesn't ask the app
    func testOrdinaryBlockDoesNotAskTheAppAboutItsWindows() {
        TestApp.other.axStateForTests = AxAppState(
            isActive: true, isHidden: false, frontmostAppBundleId: nil,
            focusedWindowId: 3, mainWindowId: 3, windows: [], captureMs: 0,
        )
        defer { TestApp.other.axStateForTests = nil }
        _ = updateFocusCache(otherWorkspace)
        XCTAssertEqual(flushedRecords("focus-blocked").count, 1)
        XCTAssertEqual(fixture.records("app-window-state").count, 0)
    }

    /// One line per workspace whose windows actually moved, and none for a layout pass that moved nothing
    func testWorkspaceSwitchLogsTheWindowsItParksAndUnparks() async throws {
        for window in Workspace.all.flatMap(\.allLeafWindowsRecursive) {
            (window as! TestWindow).remembersParkingForTests = true
        }
        try await layoutWorkspaces()
        try await layoutWorkspaces()
        var parked = flushedRecords("windows-parked")
        XCTAssertEqual(parked.map { $0["workspace"] as? String }, ["other"])
        XCTAssertEqual(parked.first?["windowIds"] as? [Int], [3])
        XCTAssertEqual(fixture.records("windows-unparked").count, 0)

        check(Workspace.get(byName: "other").focusWorkspace())
        try await layoutWorkspaces()
        parked = flushedRecords("windows-parked")
        XCTAssertEqual(parked.map { $0["workspace"] as? String }, ["other", "focused"])
        XCTAssertEqual(parked.last?["windowIds"] as? [Int], [1, 2])
        let unparked = try XCTUnwrap(fixture.records("windows-unparked").singleOrNil())
        XCTAssertEqual(unparked["workspace"] as? String, "other")
        XCTAssertEqual(unparked["windowIds"] as? [Int], [3])
    }

    /// The previous window is hidden, so focus goes to a shown one: three different windows
    func testBlockAfterHideNamesThreeDistinctWindows() throws {
        (current as! TestWindow).isMacosAppHiddenForTests = true
        _ = updateFocusCache(otherWorkspace)
        let block = try XCTUnwrap(flushedRecords("focus-blocked").singleOrNil())
        XCTAssertEqual(block["rejectedWindowId"] as? Int, 3)
        XCTAssertEqual(block["previousWindowId"] as? Int, 1)
        XCTAssertEqual(block["restoreAction"] as? String, "recent-shown-window")
        XCTAssertEqual(block["restoreTargetWindowId"] as? Int, 2)
    }

    func testBlockFromAnEmptyWorkspaceKeepsTheWorkspaceName() throws {
        check(Workspace.get(byName: "empty").focusWorkspace())
        _ = updateFocusCache(otherWorkspace)
        let block = try XCTUnwrap(flushedRecords("focus-blocked").singleOrNil())
        XCTAssertNil(block["previousWindowId"])
        XCTAssertEqual(block["previousWorkspace"] as? String, "empty")
        XCTAssertEqual(block["restoreAction"] as? String, "none")
    }

    func testPendingClickLogsBothWindowsWithoutRequestingFocus() throws {
        let clicked = TestWindow.new(id: 4, parent: focus.workspace.rootTilingContainer, app: .other)
        markUserInitiatedFocusChange(source: .mouseDown, clickedWindow: clicked)
        XCTAssertFalse(updateFocusCache(otherWorkspace))
        let block = try XCTUnwrap(flushedRecords("focus-blocked").singleOrNil())
        XCTAssertEqual(block["reason"] as? String, "pending-click")
        XCTAssertEqual(block["rejectedWindowId"] as? Int, 3)
        XCTAssertEqual(block["clickedWindowId"] as? Int, 4)
        XCTAssertEqual(block["restoreAction"] as? String, "none")
        XCTAssertNil(block["restoreTargetWindowId"])
    }

    func testGraceOpensAndAdmitsTheChange() {
        markUserInitiatedFocusChange(source: .mouseDown)
        XCTAssertTrue(updateFocusCache(otherWorkspace))
        XCTAssertEqual(flushedRecords("grace-opened").map { $0["source"] as? String }, ["mouse-down"])
        XCTAssertEqual(fixture.records("focus-blocked").count, 0)
    }

    func testLaunchKeyPullIsLoggedInPlaceOfABlock() throws {
        markLaunchKeyPress()
        XCTAssertTrue(updateFocusCache(otherWorkspace))
        XCTAssertEqual(flushedRecords("launch-key-pressed").count, 1)
        let pull = try XCTUnwrap(fixture.records("window-pulled").singleOrNil())
        XCTAssertEqual(pull["mode"] as? String, "cross-workspace")
        XCTAssertEqual(pull["windowId"] as? Int, 3)
        XCTAssertEqual(pull["appBundleId"] as? String, "dev.airlock.other-test-app")
        XCTAssertEqual(pull["fromWorkspace"] as? String, "other")
        XCTAssertEqual(pull["toWorkspace"] as? String, "focused")
        XCTAssertEqual(fixture.records("focus-blocked").count, 0)
    }

    func testPauseAndResumeAreLoggedOncePerChange() {
        sessionCoordinator.setEnabled(false)
        sessionCoordinator.setEnabled(false)
        sessionCoordinator.setEnabled(true)
        writer.drain()
        let lifecycle = fixture.records.compactMap { $0["_event"] as? String }.filter { ["paused", "resumed"].contains($0) }
        XCTAssertEqual(lifecycle, ["paused", "resumed"])
    }

    func testWarningTextNamesTheLastWrite() {
        let healthy = EventLogWriter.Health(isFailing: false, isStale: false, lastSuccess: nil)
        XCTAssertNil(eventLogWarning(healthy, path: "/tmp/events.jsonl"))
        let never = EventLogWriter.Health(isFailing: true, isStale: false, lastSuccess: nil)
        XCTAssertEqual(eventLogWarning(never, path: "/tmp/events.jsonl"), "Event log not writing. Last write: never. /tmp/events.jsonl")
        let stale = EventLogWriter.Health(isFailing: false, isStale: true, lastSuccess: Date())
        XCTAssertNotNil(eventLogWarning(stale, path: "/tmp/events.jsonl"))
    }
}
