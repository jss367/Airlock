@testable import AppBundle
import AppKit
import Common
import XCTest

@MainActor
final class WorkspaceWorkflowTest: XCTestCase {
    override func setUp() async throws {
        setUpWorkspacesForTests()
        RecentActivity.shared.clear()
    }

    func testShorthandRespectsExplicitOverrideAndRename() throws {
        let toml = """
            config-version = 2
            [workspaces]
            move-and-follow-modifier = "ctrl-option-shift"
            [workspaces.names]
            Dev = "d"
            Mail = "m"
            [mode.main.binding]
            shift-ctrl-option-m = "workspace Dev"
            [workspace-hints]
            Dev = "D"
            [workspace-icons]
            Dev = "⚙"
            [workspace-colors]
            Dev = "#3478F6"
            [app-behavior]
            "test.app" = "new-window-if-absent"
            [app-workspaces]
            "test.other" = "Dev"
            """
        let (parsed, errors) = parseConfig(renameWorkspaceInConfig(toml, from: "Dev", to: "Code"))
        XCTAssertEqual(errors, [])
        XCTAssertFalse(configStillReferences(parsed, workspace: "Dev"))
        XCTAssertEqual(parsed.workspaceHints["Code"], "d")
        XCTAssertEqual(parsed.appWorkspaces["test.other"], "Code")
        XCTAssertEqual(parsed.appBehavior["test.app"], .newWindow)
        let bindings = try XCTUnwrap(parsed.modes[mainModeId]?.bindings)
        let generated = try XCTUnwrap(bindings.values.first { $0.descriptionWithKeyNotation == "ctrl-option-shift-d" })
        XCTAssertTrue((generated.commands.first as? MoveNodeToWorkspaceCommand)?.args.focusFollowsWindow == true)
        XCTAssertTrue(bindings.values.contains { $0.descriptionWithKeyNotation == "shift-ctrl-option-m" && $0.commands.first is WorkspaceCommand })
    }

    func testAppPreferenceEditorPreservesLiteralBundleIdsAndComments() throws {
        for quote in ["'", "\""] {
            let lines = ["[app-behavior]", "\(quote)com.example.App\(quote) = 'visit' # keep"]
            let changed = try setTomlValueInLines(lines, table: "app-behavior", key: "com.example.App", value: "'follow-project'")
            XCTAssertEqual(changed.last, "\(quote)com.example.App\(quote) = 'follow-project' # keep")
            XCTAssertEqual(parseConfig(changed.joined(separator: "\n")).config.appBehavior["com.example.App"], .project)
            XCTAssertEqual(try removeTomlValueInLines(changed, table: "app-behavior", key: "com.example.App"), ["[app-behavior]"])
        }
        let added = try setTomlValueInLines([], table: "app-behavior", key: "com.example.App", value: "'bring'")
        XCTAssertEqual(parseConfig(added.joined(separator: "\n")).config.appBehavior["com.example.App"], .bring)
    }

    func testInvalidPreferencesReportErrors() {
        for text in ["[workspace-hints]\nA = 'd'\nB = 'D'", "[workspace-hints]\nA = 'x'",
                     "[workspace-nicknames]\nA = 1", "[workspace-nicknames]\nA = '   '",
                     "[workspace-nicknames]\nA = \"One\\nTwo\"", "[workspace-nicknames]\nprev = 'Previous'",
                     "[workspace-colors]\nA = 'yellow'", "[app-behavior]\nApp = 'unknown'", "[app-workspaces]\nApp = 'prev'"]
        {
            XCTAssertFalse(parseConfig(text).errors.isEmpty, text)
        }
    }

    func testRenameMovesNicknameWithWorkspaceAndPreservesItsText() {
        let text = """
            [workspace-nicknames]
            M = "Money"
            W = "M"
            [mode.main.binding]
            """
        let (original, errors) = parseConfig(text, mergeWithDefaults: false)
        XCTAssertEqual(errors, [])
        XCTAssertTrue(configStillReferences(original, workspace: "M"))
        let renamed = renameWorkspaceInConfig(text, from: "M", to: "F")
        let (parsed, renameErrors) = parseConfig(renamed, mergeWithDefaults: false)
        XCTAssertEqual(renameErrors, [])
        XCTAssertFalse(configStillReferences(parsed, workspace: "M"))
        XCTAssertEqual(parsed.workspaceNicknames, ["F": "Money", "W": "M"])
    }

    func testHintsStayStableAcrossWindowCountsAndArePrefixFree() {
        var preferences = Config()
        preferences.workspaceHints = ["Development": "d"]
        preferences.persistentWorkspaces = ["Development", "Design"]
        let entries = (0 ..< 50).map { index -> OverviewWorkspace in
            let name = index == 0 ? "Development" : "Space\(index)"
            let window = OverviewWindow(id: UInt32(index), appName: "Test", title: "", icon: nil)
            return OverviewWorkspace(name: name, isFocused: index == 0, windows: [window])
        }
        let hints = overviewTargetHints(workspaces: entries, preferences: preferences)
        XCTAssertEqual(hints[.workspace("Development")], "d")
        XCTAssertEqual(hints.count, 100)
        XCTAssertEqual(Set(hints.values).count, 100)
        for hint in hints.values { XCTAssertFalse(hints.values.contains { $0 != hint && $0.hasPrefix(hint) }) }
        let fewer = overviewTargetHints(workspaces: [entries[0]], preferences: preferences)
        XCTAssertEqual(fewer[.workspace("Development")], "d")
    }

    func testScopeChangePreservesWindowAcrossReordering() {
        func group(_ pid: Int32, _ ids: [UInt32]) -> AppGroup {
            AppGroup(id: pid, pid: pid, name: "Test", icon: NSImage(), windows: ids.map {
                AppGroupWindow(id: $0, windowId: $0, title: "Window", workspace: "Here")
            })
        }
        let state = AppSwitcherState(groups: [group(1, [11, 12])], selectedAppIndex: 0)
        state.cycleWindow(offset: 1)
        state.replaceGroups([group(2, [20]), group(1, [13, 11, 12])])
        XCTAssertEqual(state.selectedAppIndex, 1)
        XCTAssertEqual(state.selectedWindowIndex, 2)
        state.replaceGroups([group(2, [20])])
        XCTAssertEqual(state.selectedAppIndex, 0)
        XCTAssertEqual(state.selectedWindowIndex, 0)
        XCTAssertEqual(config.activeAppSwitchingScope, .workspace)
    }

    func testSendBackUsesFirstOriginAndRestoresPosition() {
        let start = focus.workspace
        let window = TestWindow.new(id: 1, parent: start.rootTilingContainer, adaptiveWeight: 3)
        TestWindow.new(id: 2, parent: start.rootTilingContainer)
        let io = CmdIo(stdin: .emptyStdin)
        XCTAssertTrue(summonAppWindow(window, to: Workspace.get(byName: "A"), io: io))
        XCTAssertTrue(summonAppWindow(window, to: Workspace.get(byName: "B"), io: io))
        XCTAssertTrue(windowHistory.sendBack(window, io))
        XCTAssertTrue(window.nodeWorkspace === start)
        XCTAssertEqual(window.ownIndex, 0)
        XCTAssertEqual(getWeightOrNil(window), 3)
        XCTAssertNil(window.summonOrigin)
        XCTAssertTrue(windowHistory.undo(io))
        XCTAssertEqual(window.nodeWorkspace?.name, "B")
        XCTAssertTrue(window.isFloating)
        XCTAssertEqual(window.summonOrigin?.workspaceName, start.name)
    }

    func testSendBackPreservesEditsAfterOriginalSplitDisappears() {
        let start = focus.workspace
        let root = start.rootTilingContainer
        let split = TilingContainer.newVTiles(parent: root, adaptiveWeight: 2)
        let window = TestWindow.new(id: 1, parent: split)
        let sibling = TestWindow.new(id: 2, parent: split)
        let other = TestWindow.new(id: 3, parent: root)
        let io = CmdIo(stdin: .emptyStdin)
        XCTAssertTrue(summonAppWindow(window, to: Workspace.get(byName: "Other"), io: io))

        sibling.bind(to: root, adaptiveWeight: 4, index: INDEX_BIND_LAST)
        split.unbindFromParent()
        root.layout = .accordion
        XCTAssertTrue(windowHistory.sendBack(window, io))
        XCTAssertTrue(window.parent === root)
        XCTAssertTrue(start.rootTilingContainer === root)
        XCTAssertEqual(root.layout, .accordion)
        XCTAssertEqual(root.children.filter { $0 !== window }, [other, sibling])
        XCTAssertEqual(getWeightOrNil(sibling), 4)
    }

    func testUndoFloatingResizeLeavesTiledWindowsAlone() async throws {
        let workspace = focus.workspace
        let root = workspace.rootTilingContainer
        let tiled = TestWindow.new(id: 1, parent: root)
        TestWindow.new(id: 2, parent: root)
        let initial = Rect(topLeftX: 70, topLeftY: 40, width: 440, height: 300)
        let floating = TestWindow.new(id: 3, parent: workspace, rect: initial)
        XCTAssertTrue(floating.focusWindow())
        try await parseCommand("resize --floating width +50").cmdOrDie.run(.defaultEnv, .emptyStdin)
        XCTAssertNotEqual(floating._rect, initial)
        tiled.setWeight(root.orientation, 4)
        XCTAssertTrue(windowHistory.undo(CmdIo(stdin: .emptyStdin)))
        XCTAssertEqual(floating._rect, initial)
        XCTAssertTrue(workspace.rootTilingContainer === root)
        XCTAssertEqual(getWeightOrNil(tiled), 4)
    }

    func testRepeatedBalanceKeepsUndoAfterFloatingWindowCloses() async throws {
        let workspace = focus.workspace
        let first = TestWindow.new(id: 1, parent: workspace.rootTilingContainer, adaptiveWeight: 3)
        TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        let floating = TestWindow.new(id: 3, parent: workspace)
        XCTAssertTrue(floating.focusWindow())
        for _ in 0 ..< 2 {
            try await parseCommand("balance-sizes").cmdOrDie.run(.defaultEnv, .emptyStdin)
        }
        XCTAssertEqual(getWeightOrNil(first), 1)
        floating.closeAxWindow()
        XCTAssertTrue(windowHistory.undo(CmdIo(stdin: .emptyStdin)))
        XCTAssertEqual(getWeightOrNil(first), 3)
    }

    func testUndoMoveAndLayoutThroughCommands() async throws {
        let start = focus.workspace
        let first = TestWindow.new(id: 11, parent: start.rootTilingContainer)
        TestWindow.new(id: 12, parent: start.rootTilingContainer)
        XCTAssertTrue(first.focusWindow())
        for action in ["layout accordion", "move-node-to-workspace Other", "move right", "resize width +10"] {
            let result = try await parseCommand(action).cmdOrDie.run(.defaultEnv, .emptyStdin)
            XCTAssertEqual(result.exitCode, 0, action)
            let undo = try await parseCommand("undo-window-action").cmdOrDie.run(.defaultEnv, .emptyStdin)
            XCTAssertEqual(undo.exitCode, 0, action)
            XCTAssertEqual(start.rootTilingContainer.layout, .tiles)
            XCTAssertEqual(start.rootTilingContainer.allLeafWindowsRecursive.map(\.windowId), [11, 12])
            XCTAssertTrue(focus.windowOrNil === first)
        }
        XCTAssertFalse(windowHistory.undo(CmdIo(stdin: .emptyStdin)))
    }

    func testUndoWorkspaceWideActionsWhileFloatingWindowIsFocused() async throws {
        let workspace = focus.workspace
        workspace.rootTilingContainer.apply {
            TestWindow.new(id: 21, parent: $0, adaptiveWeight: 3)
            TilingContainer.newVTiles(parent: $0, adaptiveWeight: 2).apply {
                TestWindow.new(id: 22, parent: $0, adaptiveWeight: 1)
                TestWindow.new(id: 23, parent: $0, adaptiveWeight: 4)
            }
        }
        let floating = TestWindow.new(id: 24, parent: workspace)
        XCTAssertTrue(floating.focusWindow())
        let layout = workspace.rootTilingContainer.layoutDescription
        for action in ["flatten-workspace-tree", "balance-sizes"] {
            let result = try await parseCommand(action).cmdOrDie.run(.defaultEnv, .emptyStdin)
            XCTAssertEqual(result.exitCode, 0, action)
            XCTAssertTrue(windowHistory.undo(CmdIo(stdin: .emptyStdin)), action)
            XCTAssertEqual(workspace.rootTilingContainer.layoutDescription, layout, action)
            let windows = workspace.rootTilingContainer.allLeafWindowsRecursive
            XCTAssertEqual(windows.map { getWeightOrNil($0) }, [3, 1, 4], action)
            let restoredNested = try XCTUnwrap(windows[1].parent as? TilingContainer, action)
            XCTAssertEqual(getWeightOrNil(restoredNested), 2, action)
            XCTAssertTrue(floating.isFloating, action)
            XCTAssertTrue(focus.windowOrNil === floating, action)
        }
    }

    func testUndoFloatingFrameAndRefuseStaleWindow() async throws {
        let initial = Rect(topLeftX: 70, topLeftY: 40, width: 440, height: 300)
        let window = TestWindow.new(id: 5, parent: focus.workspace, rect: initial)
        XCTAssertTrue(window.focusWindow())
        for action in ["move --floating left", "resize --floating width +50", "window-frame left-half"] {
            try await parseCommand(action).cmdOrDie.run(.defaultEnv, .emptyStdin)
            XCTAssertNotEqual(window._rect, initial)
            XCTAssertTrue(windowHistory.undo(CmdIo(stdin: .emptyStdin)))
            XCTAssertEqual(window._rect, initial)
        }
        try await parseCommand("move --floating up").cmdOrDie.run(.defaultEnv, .emptyStdin)
        window.closeAxWindow()
        let replacement = TestWindow.new(id: 5, parent: focus.workspace)
        XCTAssertFalse(windowHistory.undo(CmdIo(stdin: .emptyStdin)))
        XCTAssertNil(replacement._rect)
    }

    func testTemplateRoundTripWithDifferentWindowIds() throws {
        let workspace = focus.workspace
        let root = workspace.rootTilingContainer
        root.layout = .accordion
        TestWindow.new(id: 111, parent: root, adaptiveWeight: 3)
        TestWindow.new(id: 112, parent: root, app: .other)
        let template = try XCTUnwrap(WorkspaceTemplate.capture(workspace, name: "Project"))
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "templates.json")
        try TemplateLibrary(url: url).save([template])
        let library = TemplateLibrary(url: url)
        XCTAssertEqual(library.templates, [template])
        XCTAssertEqual(template.tiling.allWindows.map(\.id), [0, 1])
        let next = Workspace.get(byName: "NextProject")
        let b = TestWindow.new(id: 207, parent: next, app: .other)
        let a = TestWindow.new(id: 208, parent: next)
        template.arrange([0: a, 1: b], in: next)
        XCTAssertEqual(next.rootTilingContainer.layout, .accordion)
        XCTAssertEqual(next.rootTilingContainer.allLeafWindowsRecursive.map(\.windowId), [208, 207])
        XCTAssertEqual(getWeightOrNil(a), 3)
        XCTAssertEqual(workspace.rootTilingContainer.allLeafWindowsRecursive.map(\.windowId), [111, 112])
    }

    func testTemplateStartsInNewWorkspaceAndRefusesOccupiedTarget() async throws {
        defer { resetFocusCacheForTests() }
        config.focusFlash.enabled = false
        config.quickSwitcher.enabled = false
        let original = TestWindow.new(id: 301, parent: focus.workspace.rootTilingContainer)
        XCTAssertTrue(original.focusWindow())
        original.nativeFocus()
        let template = try XCTUnwrap(WorkspaceTemplate.capture(focus.workspace, name: "Base"))
        let library = TemplateLibrary(url: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let folder = URL(filePath: "/tmp/sample-project")
        let launch: TemplateLibrary.Launch = { _, selectedFolder, workspace, token in
            try token.validateAdmission()
            XCTAssertEqual(selectedFolder, folder)
            XCTAssertTrue(workspace === focus.workspace)
            XCTAssertTrue(Workspace.all.contains { $0 === workspace })
            let new = TestWindow.new(id: 302, parent: workspace.rootTilingContainer)
            new.nativeFocus()
            return new
        }
        try await library.open(template, name: "Sample", folder: folder, launch: launch)
        XCTAssertEqual(focus.workspace.name, "Sample")
        XCTAssertEqual(focus.workspace.projectFolder, folder)
        XCTAssertEqual(focus.windowOrNil?.windowId, 302)
        do {
            try await library.open(template, name: "Sample", launch: { _, _, _, _ in
                XCTFail("Must not launch into an occupied workspace")
                return original
            })
            XCTFail("Expected rejection")
        } catch is TemplateError {}
        XCTAssertFalse(library.running)
        XCTAssertEqual(focus.workspace.allLeafWindowsRecursive.map(\.windowId), [302])
    }

    func testCodingProjectKeepsExistingWindowsOnTheirWorkspace() async throws {
        defer { resetFocusCacheForTests() }
        config.focusFlash.enabled = false
        config.quickSwitcher.enabled = false
        let editor = try XCTUnwrap(TestApp.shared.rawAppBundleId)
        let browser = try XCTUnwrap(TestApp.other.rawAppBundleId)
        let terminal = TestApp(pid: 2, bundleId: "com.apple.Terminal")
        defer {
            terminal.focusedWindow = nil
            terminal.windows = []
        }
        let apps = [TestApp.shared, terminal, TestApp.other]
        let start = focus.workspace
        let oldEditor = TestWindow.new(id: 401, parent: start.rootTilingContainer)
        TestWindow.new(id: 402, parent: start.rootTilingContainer, app: .other)
        XCTAssertTrue(oldEditor.focusWindow())
        oldEditor.nativeFocus()
        let original = SavedContainer(start.rootTilingContainer)
        let template = WorkspaceTemplate.coding(editor: editor, browser: browser)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let library = TemplateLibrary(url: folder.appending(path: "templates.json"))
        var index = 0
        try await library.open(template, name: "Project", folder: folder) { slot, url, workspace, _ in
            let app = try XCTUnwrap(apps.indices.contains(index) ? apps[index] : nil)
            XCTAssertEqual(slot.bundle, app.rawAppBundleId)
            XCTAssertEqual(slot.opensFolder, index < 2)
            XCTAssertEqual(url, folder)
            let window = TestWindow.new(id: UInt32(410 + index), parent: workspace.rootTilingContainer, app: app)
            index += 1
            window.nativeFocus()
            return window
        }
        XCTAssertEqual(SavedContainer(start.rootTilingContainer), original)
        let root = focus.workspace.rootTilingContainer
        XCTAssertEqual(root.allLeafWindowsRecursive.map(\.windowId), [410, 411, 412])
        XCTAssertEqual(root.orientation, .h)
        XCTAssertEqual(root.children.count, 2)
        XCTAssertEqual((root.children.last as? TilingContainer)?.orientation, .v)
        XCTAssertEqual(focus.windowOrNil?.windowId, 410)
    }

    func testCheckpointUsesCachedPosition() throws {
        let window = TestWindow.new(id: 32, parent: focus.workspace)
        let rect = try XCTUnwrap(window.nodeMonitor?.rect)
        window.lastFloatingFrame = Rect(topLeftX: rect.center.x, topLeftY: rect.center.y, width: 300, height: 150)
        let state = SavedWorkspaceState.capture(floatingPosition: checkpointPosition)
        XCTAssertEqual(state.workspaces.first?.floating.first?.position, CGPoint(x: 0.5, y: 0.5))
    }

    func testReturnDoesNotAuthorizeAppPreferencesOnUnrelatedActivation() throws {
        let home = Workspace.get(byName: "Home")
        let current = TestWindow.new(id: 40, parent: focus.workspace.rootTilingContainer)
        let remote = TestWindow.new(id: 41, parent: home.rootTilingContainer, app: .other)
        XCTAssertTrue(current.focusWindow())
        _ = updateFocusCache(current)
        XCTAssertFalse(updateFocusCache(remote))
        let entry = try XCTUnwrap(RecentActivity.shared.entries.first)
        RecentActivity.shared.dismiss(entry)
        XCTAssertTrue(focusAttention.pending.isEmpty)
        XCTAssertTrue(RecentActivity.shared.entries.isEmpty)
        let id = try XCTUnwrap(remote.app.rawAppBundleId)
        let workspace = focus.workspace
        workspace.projectFolder = URL(filePath: "/tmp/sample-project")
        defer { workspace.projectFolder = nil }
        for rule in [AppBehavior.visit, .project, .newWindow] {
            config.appBehavior[id] = rule
            markLaunchKeyPress()
            XCTAssertFalse(updateFocusCache(remote))
            XCTAssertFalse(consumeLaunchKeyPress())
            XCTAssertTrue(focus.windowOrNil === current)
            XCTAssertTrue(remote.nodeWorkspace === home)
        }
        config.appBehavior[id] = .bring
        config.appWorkspaces[id] = home.name
        markLaunchKeyPress()
        XCTAssertFalse(updateFocusCache(remote))
        XCTAssertTrue(focus.windowOrNil === current)
        XCTAssertTrue(remote.nodeWorkspace === home)
        XCTAssertNil(remote.summonOrigin)
    }
}
