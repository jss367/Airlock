@testable import AppBundle
import AppKit
import Common
import XCTest

@MainActor final class DynamicBindingSessionTest: XCTestCase {
    override func setUp() async throws {
        setUpWorkspacesForTests()
        config.quickSwitcher.enabled = false
        config.focusFlash.enabled = false
        sessionCoordinator.setEnabled(true)
        activeMode = mainModeId
        BindingTargetFixtureCommand.calls = []
        HotkeyModifiersFixtureCommand.seen = []
    }
    override func tearDown() async throws {
        config.modes = [mainModeId: Mode(bindings: [:])]
        sessionCoordinator.setEnabled(true)
        activeMode = mainModeId
        resetFocusCacheForTests()
    }
    func testReusedChordReportsAndRunsTheBindingInTheActiveMode() async throws {
        let main = HotkeyBinding([.control, .shift], .k, [BindingTargetFixtureCommand(label: "main")], descriptionWithKeyNotation: "ctrl-shift-k")
        let other = HotkeyBinding([.control, .shift], .k, [BindingTargetFixtureCommand(label: "other")], descriptionWithKeyNotation: "shift-ctrl-k")
        config.modes = [
            mainModeId: Mode(bindings: [main.descriptionWithKeyCode: main]),
            "other": Mode(bindings: [other.descriptionWithKeyCode: other]),
        ]
        activeMode = "other"

        let received = expectation(description: "active binding event")
        let outbox = SubscriberOutbox(send: { event in
            let data = try! JSONEncoder().encode(event)
            let fields = try! JSONDecoder().decode([String: String].self, from: data)
            XCTAssertEqual(fields["mode"], "other")
            XCTAssertEqual(fields["binding"], "shift-ctrl-k")
            received.fulfill()
            return true
        }, onClose: {})
        let subscriber = registerSubscriber(outbox, events: [.bindingTriggered])
        defer { removeSubscriber(subscriber) }

        try await dispatchHotkey(main.descriptionWithKeyCode)
        await fulfillment(of: [received], timeout: 2)
        XCTAssertEqual(BindingTargetFixtureCommand.calls, ["other"])
    }
    func testBindingRemovedByEarlierFakeReloadDoesNotExecuteOldTarget() async throws {
        installFixtureBinding("old")
        try await runHotkeyCommandSession([FakeReloadBindingFixtureCommand(label: nil), parseCommand("trigger-binding option-x --mode main").cmdOrDie])
        XCTAssertEqual(BindingTargetFixtureCommand.calls, [])
    }
    func testCommandsSeeTheModifiersOfTheHotkeyThatRanThem() async throws {
        try await runHotkeyCommandSession([HotkeyModifiersFixtureCommand()], modifiers: [.command, .shift])
        try await runHotkeyCommandSession([HotkeyModifiersFixtureCommand()])
        XCTAssertEqual(HotkeyModifiersFixtureCommand.seen, [[.command, .shift], nil])
        XCTAssertNil(runningHotkeyModifiers)
    }
    func testParsedTriggerCanBeReusedAgainstLiveBindings() async throws {
        let trigger = parseCommand("trigger-binding option-x --mode main").cmdOrDie
        installFixtureBinding("old")
        try await runHotkeyCommandSession([trigger])
        installFixtureBinding("new")
        try await runHotkeyCommandSession([trigger])
        XCTAssertEqual(BindingTargetFixtureCommand.calls, ["old", "new"])
        XCTAssertTrue(TrayMenuModel.shared.isEnabled)
        XCTAssertEqual(activeMode, mainModeId)
    }
    func testTriggerReservesIntentEvenWhenQueryChangesNonEnableTargetToEnable() async throws {
        let oldBinding = HotkeyBinding(.option, .x, [BindingTargetFixtureCommand(label: "old")], descriptionWithKeyNotation: "option-x")
        config.modes["fixture"] = Mode(bindings: [oldBinding.descriptionWithKeyCode: oldBinding])
        var queries = 0
        appForTests = DynamicBindingQueryFixtureApp {
            queries += 1
            if queries > 1 { return nil }
            await Task.yield()
            let changed = HotkeyBinding(.option, .x, [parseCommand("enable toggle").cmdOrDie], descriptionWithKeyNotation: "option-x")
            config.modes["fixture"] = Mode(bindings: [changed.descriptionWithKeyCode: changed])
            let request = ClientRequest(args: ["enable", "off"], stdin: "", windowId: nil, workspace: nil)
            _ = try await runSocketCommandSession(parseCommand("enable off").cmdOrDie, request: request, admission: XCTUnwrap(socketCommandAdmission(parseCommand("enable off").cmdOrDie)))
            return nil
        }
        let request = ClientRequest(args: ["trigger-binding", "option-x", "--mode", "fixture"], stdin: "", windowId: nil, workspace: nil)
        do {
            _ = try await runSocketCommandSession(parseCommand("trigger-binding option-x --mode fixture").cmdOrDie, request: request, admission: XCTUnwrap(socketCommandAdmission(parseCommand("trigger-binding option-x --mode fixture").cmdOrDie)))
            XCTFail("Newer Pause must supersede the dynamically enabled binding")
        } catch is CancellationError {}
        XCTAssertEqual(queries, 2)
        XCTAssertFalse(TrayMenuModel.shared.isEnabled)
        XCTAssertEqual(BindingTargetFixtureCommand.calls, [])
    }
    func testTriggerUsesBindingChangedByEarlierFakeReload() async throws {
        installFixtureBinding("old")
        try await runHotkeyCommandSession([FakeReloadBindingFixtureCommand(), parseCommand("trigger-binding option-x --mode main").cmdOrDie])
        XCTAssertEqual(BindingTargetFixtureCommand.calls, ["new"])
    }
    func testPreviouslyMissingBindingIsLookedUpAfterEarlierFakeReload() async throws {
        try await runHotkeyCommandSession([FakeReloadBindingFixtureCommand(), parseCommand("trigger-binding option-x --mode main").cmdOrDie])
        XCTAssertEqual(BindingTargetFixtureCommand.calls, ["new"])
    }
}

@MainActor private func installFixtureBinding(_ label: String) {
    let binding = HotkeyBinding(.option, .x, [BindingTargetFixtureCommand(label: label)], descriptionWithKeyNotation: "option-x")
    config.modes[mainModeId] = Mode(bindings: [binding.descriptionWithKeyCode: binding])
}
private struct FakeReloadBindingFixtureCommand: Command {
    var label: String? = "new"
    let args = EnableCmdArgs(rawArgs: [], targetState: .on)
    let shouldResetClosedWindowsCache = false
    func run(_ env: CmdEnv, _ io: CmdIo) -> Bool {
        if let label { installFixtureBinding(label) }
        else { config.modes[mainModeId] = Mode(bindings: [:]) }
        // In-memory replacement only: no config file, reload, activation or key registration.
        return true
    }
}
private struct HotkeyModifiersFixtureCommand: Command {
    @MainActor static var seen: [NSEvent.ModifierFlags?] = []
    let args = EnableCmdArgs(rawArgs: [], targetState: .on)
    let shouldResetClosedWindowsCache = false
    func run(_ env: CmdEnv, _ io: CmdIo) -> Bool { Self.seen.append(runningHotkeyModifiers); return true }
}
private struct BindingTargetFixtureCommand: Command {
    @MainActor static var calls: [String] = []
    let label: String
    let args = EnableCmdArgs(rawArgs: [], targetState: .on)
    let shouldResetClosedWindowsCache = false
    func run(_ env: CmdEnv, _ io: CmdIo) -> Bool { Self.calls.append(label); return true }
}

private final class DynamicBindingQueryFixtureApp: AbstractApp {
    let pid: Int32 = 999_381
    let rawAppBundleId: String? = "fixture.dynamic-binding"
    let name: String? = "Fixture"
    let execPath: String? = nil
    let bundlePath: String? = nil
    private let query: @MainActor () async throws -> Window?
    init(_ query: @MainActor @escaping () async throws -> Window?) { self.query = query }
    @MainActor func getFocusedWindow() async throws -> Window? { try await query() }
}
