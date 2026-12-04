@testable import AppBundle
import Common
import XCTest

@MainActor
final class ConfigTest: XCTestCase {
    func testReservedWorkspaceNamesAreRejectedAtTheirDeclaration() {
        let (parsed, errors) = parseConfig("""
            config-version = 2
            inherit-default-bindings = false
            persistent-workspaces = ["Mail", "prev"]
            [workspaces.names]
            next = "n"
            Work = "w"
            """)
        assertEquals(errors, [
            .semantic(.rootKey("persistent-workspaces") + .index(1), "'prev' is a reserved workspace name"),
            .semantic(.rootKey("workspaces") + .key("names") + .key("next"), "'next' is a reserved workspace name"),
        ])
        assertEquals(Array(parsed.persistentWorkspaces), ["Work"])
        XCTAssertNil(parsed.modes[mainModeId]?.bindings["option-n"])
    }

    func testParseI3Config() {
        let toml = try! String(contentsOf: projectRoot.appending(component: "docs/config-examples/i3-like-config-example.toml"), encoding: .utf8)
        let (i3Config, errors) = parseConfig(toml)
        assertEquals(errors, [])
        assertEquals(i3Config.execConfig, defaultConfig.execConfig)
        assertEquals(i3Config.enableNormalizationFlattenContainers, false)
        assertEquals(i3Config.enableNormalizationOppositeOrientationForNestedContainers, false)
    }

    func testParseDefaultConfig() {
        let toml = try! String(contentsOf: projectRoot.appending(component: "docs/config-examples/default-config.toml"), encoding: .utf8)
        let (config, errors) = parseConfig(toml)
        assertEquals(errors, [])
        // Workspaces 1-9 only. Lettered ones would take option-<letter> away from typing
        assertEquals(Array(config.persistentWorkspaces), (1 ... 9).map(String.init))
        let boundWorkspaces = config.modes[mainModeId]!.bindings.values.flatMap(\.commands).compactMap {
            (($0 as? WorkspaceCommand)?.args.target.val ?? ($0 as? MoveNodeToWorkspaceCommand)?.args.target.val)?.workspaceNameOrNil()?.raw
        }
        assertEquals(Set(boundWorkspaces), Set(config.persistentWorkspaces))
    }

    func testConfigVersionOutOfBounds() {
        let (_, errors) = parseConfig(
            """
            config-version = 0
            """,
        )
        assertEquals(errors.descriptions, ["config-version: Must be in [1, 2] range"])
    }

    func testParseFocusWorkspaceOnMouseClick() {
        let (config, errors) = parseConfig(
            """
            focus-workspace-on-mouse-click = false
            """,
        )
        assertEquals(errors, [])
        assertEquals(config.focusWorkspaceOnMouseClick, false)
    }

    func testParseTileNewWindows() {
        assertEquals(Config().tileNewWindows, true)
        let (config, errors) = parseConfig(
            """
            tile-new-windows = false
            """,
        )
        assertEquals(errors, [])
        assertEquals(config.tileNewWindows, false)
    }

    func testParseFeatureSwitchesForBindings() {
        let (config, errors) = parseConfig(
            """
            enable-window-management = false
            enable-workspace-app-switching = false
            enable-keyboard-shortcuts = false
            """,
        )
        assertEquals(errors, [])
        assertEquals(config.enableWindowManagement, false)
        assertEquals(config.enableWorkspaceAppSwitching, false)
        assertEquals(config.enableKeyboardShortcuts, false)
    }

    func testActiveBindingsFollowFeatureSwitches() {
        let bindings = defaultConfig.modes[mainModeId]!.bindings
        let all = Set(bindings.values.map(\.descriptionWithKeyNotation))
        let appSwitching: Set = ["cmd-tab", "shift-cmd-tab", "cmd-backtick", "shift-cmd-backtick"]
        func activeKeys(appSwitching: Bool, shortcuts: Bool) -> Set<String> {
            var config = defaultConfig
            config.enableWorkspaceAppSwitching = appSwitching
            config.enableKeyboardShortcuts = shortcuts
            return Set(activeBindings(bindings, config).values.map(\.descriptionWithKeyNotation))
        }
        assertEquals(activeKeys(appSwitching: true, shortcuts: true), all)
        assertEquals(activeKeys(appSwitching: true, shortcuts: false), appSwitching)
        assertEquals(activeKeys(appSwitching: false, shortcuts: true), all.subtracting(appSwitching))
        assertEquals(activeKeys(appSwitching: false, shortcuts: false), [])
    }

    func testShortcutsWithoutWindowManagement() {
        let (config, errors) = parseConfig("enable-window-management = false")
        assertEquals(errors, [])
        XCTAssertFalse(config.enableWindowManagement)
        XCTAssertTrue(config.enableKeyboardShortcuts)
        let bindings = defaultConfig.modes[mainModeId]!.bindings
        let active = activeBindings(bindings, config)
        XCTAssertFalse(active.values.contains { $0.isAppSwitching })
        assertEquals(active.count, bindings.values.count(where: { !$0.isAppSwitching }))
        XCTAssertTrue(defaultConfig.enableWindowManagement)
    }

    func testDuplicatedPersistentWorkspaces() {
        let (_, errors) = parseConfig(
            """
            config-version = 2
            persistent-workspaces = ['a', 'a']
            """,
        )
        assertEquals(errors.descriptions, ["persistent-workspaces: Contains duplicated workspace names"])
    }

    func testSharedWorkspacesArePersistent() {
        let (config, errors) = parseConfig(
            """
            config-version = 2
            persistent-workspaces = ['a']
            shared-workspaces = ['chat', 'a']
            """,
        )
        assertEquals(errors.descriptions, [])
        assertEquals(Array(config.sharedWorkspaces), ["chat", "a"])
        assertEquals(Array(config.persistentWorkspaces), ["a", "chat"])
    }

    func testDuplicatedSharedWorkspaces() {
        let (_, errors) = parseConfig(
            """
            shared-workspaces = ['a', 'a']
            """,
        )
        assertEquals(errors.descriptions, ["shared-workspaces: Contains duplicated workspace names"])
    }

    func testPersistentWorkspacesAreAvailableOnlySinceVersion2() {
        let (_, errors) = parseConfig(
            """
            persistent-workspaces = ['a']
            """,
        )
        assertEquals(errors.descriptions, ["persistent-workspaces: This config option is only available since \'config-version = 2\'"])
    }

    func testQueryCantBeUsedInConfig() {
        let (_, errors) = parseConfig(
            """
            [mode.main.binding]
                option-a = 'list-apps'
            """,
        )
        XCTAssertTrue(errors.descriptions.singleOrNil()?.contains("cannot be used in config") == true)
    }

    func testSubscribeCantBeUsedInConfig() {
        let (_, errors) = parseConfig(
            """
            [mode.main.binding]
                option-a = 'subscribe --all'
            """,
        )
        assertEquals(errors.descriptions, ["mode.main.binding.option-a: Command 'subscribe' can only be run from the CLI"])
    }

    func testWorkspacesShorthandKeepsPersistentWorkspaces() {
        let (config, errors) = parseConfig(
            """
            config-version = 2
            persistent-workspaces = ['X', 'Y']
            [workspaces.names]
                1 = '1'
            """,
        )
        assertEquals(errors.descriptions, [])
        assertEquals(config.persistentWorkspaces.sorted(), ["1", "X", "Y"])
    }

    func testWorkspacesShorthandKeepsExistingBindingWrittenInOtherModifierOrder() {
        let (config, errors) = parseConfig(
            """
            [workspaces]
                move-modifier = 'shift-option'
            [workspaces.names]
                A = 'a'
            [mode.main.binding]
                option-shift-a = 'focus left'
            """,
        )
        assertEquals(errors.descriptions, [])
        let binding = config.modes[mainModeId]?.bindings["option-shift-a"]
        XCTAssertTrue(binding?.commands.singleOrNil() is FocusCommand)
    }

    func testWorkspacesShorthandRejectsNonStringModifiers() {
        let (_, errors) = parseConfig(
            """
            [workspaces]
                focus-modifier = ['cmd']
                move-modifier = 1
            [workspaces.names]
                A = 'a'
            """,
        )
        assertEquals(errors.descriptions, [
            "workspaces.focus-modifier: Expected type is 'string'. But actual type is 'array'",
            "workspaces.move-modifier: Expected type is 'string'. But actual type is 'integer'",
        ])
    }

    func testDropBindings() {
        let (config, errors) = parseConfig(
            """
            mode.main = {}
            """,
        )
        assertEquals(errors, [])
        // With merge-with-defaults, an empty main mode inherits all default bindings
        XCTAssertTrue(config.modes[mainModeId]?.bindings.isEmpty == false)
        assertEquals(config.modes[mainModeId]?.bindings, defaultConfig.modes[mainModeId]?.bindings)
    }

    func testParseMode() {
        let (config, errors) = parseConfig(
            """
            [mode.main.binding]
                option-h = 'focus left'
            """,
        )
        assertEquals(errors, [])
        let binding = HotkeyBinding(.option, .h, [FocusCommand.new(direction: .left)])
        // User binding should override default
        assertEquals(
            config.modes[mainModeId]?.bindings[binding.descriptionWithKeyCode],
            binding,
        )
        // Should also contain default bindings (more than just the one user binding)
        XCTAssertTrue(config.modes[mainModeId]!.bindings.count > 1)
    }

    func testModesMustContainDefaultModeError() {
        let (config, errors) = parseConfig(
            """
            [mode.foo.binding]
                option-h = 'focus left'
            """,
        )
        assertEquals(errors, [])
        // 'main' mode comes from defaults
        XCTAssertNotNil(config.modes[mainModeId])
        // 'foo' mode is from user config
        XCTAssertNotNil(config.modes["foo"])
    }

    func testHotkeyParseError() {
        let (config, errors) = parseConfig(
            """
            [mode.main.binding]
                option-hh = 'focus left'
                aoption-j = 'focus down'
                option-k = 'focus up'
            """,
        )
        assertEquals(
            errors.descriptions,
            [
                "mode.main.binding.aoption-j: Can\'t parse modifiers in \'aoption-j\' binding",
                "mode.main.binding.option-hh: Can\'t parse the key in \'option-hh\' binding",
            ],
        )
        let binding = HotkeyBinding(.option, .k, [FocusCommand.new(direction: .up)])
        // User binding should be present
        assertEquals(
            config.modes[mainModeId]?.bindings[binding.descriptionWithKeyCode],
            binding,
        )
        // Should also have default bindings
        XCTAssertTrue(config.modes[mainModeId]!.bindings.count > 1)
    }

    func testPermanentWorkspaceNames() {
        let (config, errors) = parseConfig(
            """
            [mode.main.binding]
                option-1 = 'workspace 1'
                option-2 = 'workspace 2'
                option-3 = ['workspace 3']
                option-4 = ['workspace 4', 'focus left']
            """,
        )
        assertEquals(errors.descriptions, [])
        // User-defined workspaces should be present
        XCTAssertTrue(config.persistentWorkspaces.contains("1"))
        XCTAssertTrue(config.persistentWorkspaces.contains("2"))
        XCTAssertTrue(config.persistentWorkspaces.contains("3"))
        XCTAssertTrue(config.persistentWorkspaces.contains("4"))
    }

    func testUnknownTopLevelKeyParseError() {
        let (config, errors) = parseConfig(
            """
            unknownKey = true
            enable-normalization-flatten-containers = false
            """,
        )
        assertEquals(
            errors.descriptions,
            ["unknownKey: Unknown top-level key"],
        )
        assertEquals(config.enableNormalizationFlattenContainers, false)
    }

    func testUnknownKeyParseError() {
        let (config, errors) = parseConfig(
            """
            enable-normalization-flatten-containers = false
            [gaps]
                unknownKey = true
            """,
        )
        assertEquals(
            errors.descriptions,
            ["gaps.unknownKey: Unknown key"],
        )
        assertEquals(config.enableNormalizationFlattenContainers, false)
    }

    func testTypeMismatch() {
        let (_, errors) = parseConfig(
            """
            enable-normalization-flatten-containers = 'true'
            """,
        )
        assertEquals(
            errors.descriptions,
            ["enable-normalization-flatten-containers: Expected type is \'bool\'. But actual type is \'string\'"],
        )
    }

    func testTomlParseError() {
        let (_, errors) = parseConfig("true")
        assertEquals(
            errors.descriptions,
            ["Error while parsing key-value pair: encountered end-of-file (at line 1, column 5)"],
        )
    }

    func testMoveWorkspaceToMonitorCommandParsing() {
        XCTAssertTrue(parseCommand("move-workspace-to-monitor --wrap-around next").cmdOrNil is MoveWorkspaceToMonitorCommand)
        XCTAssertTrue(parseCommand("move-workspace-to-display --wrap-around next").cmdOrNil is MoveWorkspaceToMonitorCommand)
    }

    func testParseTiles() {
        let command = parseCommand("layout tiles h_tiles v_tiles list h_list v_list").cmdOrNil
        XCTAssertTrue(command is LayoutCommand)
        assertEquals((command as! LayoutCommand).args.toggleBetween.val, [.tiles, .h_tiles, .v_tiles, .tiles, .h_tiles, .v_tiles])

        guard case .help = parseCommand("layout tiles -h") else {
            XCTFail()
            return
        }
    }

    func testSplitCommandAndFlattenContainersNormalization() {
        let (_, errors) = parseConfig(
            """
            enable-normalization-flatten-containers = true
            [mode.main.binding]
            [mode.foo.binding]
                option-s = 'split horizontal'
            """,
        )
        assertEquals(
            errors.descriptions,
            ["""
                The config contains:
                1. usage of 'split' command
                2. enable-normalization-flatten-containers = true
                These two settings don't play nicely together. 'split' command has no effect when enable-normalization-flatten-containers is disabled.

                My recommendation: keep the normalizations enabled, and prefer 'join-with' over 'split'.
                """],
        )
    }

    func testParseWorkspaceToMonitorAssignment() {
        let (parsed, errors) = parseConfig(
            """
            [workspace-to-monitor-force-assignment]
                workspace_name_1 = 1                            # Sequence number of the monitor (from left to right, 1-based indexing)
                workspace_name_2 = 'main'                       # main monitor
                workspace_name_3 = 'secondary'                  # non-main monitor (in case when there are only two monitors)
                workspace_name_4 = 'built-in'                   # case insensitive regex substring
                workspace_name_5 = '^built-in retina display$'  # case insensitive regex match
                workspace_name_6 = ['secondary', 1]             # you can specify multiple patterns. The first matching pattern will be used
                7 = "foo"
                w7 = ['', 'main']
                w8 = 0
                workspace_name_x = '2'                          # Sequence number of the monitor (from left to right, 1-based indexing)
            """,
        )
        assertEquals(
            parsed.workspaceToMonitorForceAssignment,
            [
                "workspace_name_1": [.sequenceNumber(1)],
                "workspace_name_2": [.main],
                "workspace_name_3": [.secondary],
                "workspace_name_4": [.caseSensitivePattern("built-in")!],
                "workspace_name_5": [.caseSensitivePattern("^built-in retina display$")!],
                "workspace_name_6": [.secondary, .sequenceNumber(1)],
                "workspace_name_x": [.sequenceNumber(2)],
                "7": [.caseSensitivePattern("foo")!],
                "w7": [.main],
                "w8": [],
            ],
        )
        assertEquals([
            "workspace-to-monitor-force-assignment.w7[0]: Empty string is an illegal monitor description",
            "workspace-to-monitor-force-assignment.w8: Monitor sequence numbers uses 1-based indexing. Values less than 1 are illegal",
        ], errors.descriptions)
        assertEquals([:], defaultConfig.workspaceToMonitorForceAssignment)
    }

    func testParseOnWindowDetected() {
        let (parsed, errors) = parseConfig(
            """
            [[on-window-detected]] # 0
                check-further-callbacks = true
                run = ['layout floating', 'move-node-to-workspace W']
            [[on-window-detected]] # 1
                if.app-id = 'com.apple.systempreferences'
                run = []
            [[on-window-detected]] # 2
            [[on-window-detected]] # 3
                run = ['move-node-to-workspace S', 'layout tiling']
            [[on-window-detected]] # 4
                run = ['move-node-to-workspace S', 'move-node-to-workspace W']
            [[on-window-detected]] # 5
                run = ['move-node-to-workspace S', 'layout h_tiles']
            """,
        )
        assertEquals(parsed.onWindowDetected, [
            WindowDetectedCallback( // 0
                matcher: WindowDetectedCallbackMatcher(
                    appId: nil,
                    appNameRegexSubstring: nil,
                    windowTitleRegexSubstring: nil,
                ),
                checkFurtherCallbacks: true,
                rawRun: [
                    LayoutCommand(args: LayoutCmdArgs(rawArgs: [], toggleBetween: [.floating])),
                    MoveNodeToWorkspaceCommand(args: MoveNodeToWorkspaceCmdArgs(workspace: "W")),
                ],
            ),
            WindowDetectedCallback( // 1
                matcher: WindowDetectedCallbackMatcher(
                    appId: "com.apple.systempreferences",
                    appNameRegexSubstring: nil,
                    windowTitleRegexSubstring: nil,
                ),
                rawRun: [],
            ),
            WindowDetectedCallback( // 3
                rawRun: [
                    MoveNodeToWorkspaceCommand(args: MoveNodeToWorkspaceCmdArgs(workspace: "S")),
                    LayoutCommand(args: LayoutCmdArgs(rawArgs: [], toggleBetween: [.tiling])),
                ],
            ),
            WindowDetectedCallback( // 4
                rawRun: [
                    MoveNodeToWorkspaceCommand(args: MoveNodeToWorkspaceCmdArgs(workspace: "S")),
                    MoveNodeToWorkspaceCommand(args: MoveNodeToWorkspaceCmdArgs(workspace: "W")),
                ],
            ),
            WindowDetectedCallback( // 5
                rawRun: [
                    MoveNodeToWorkspaceCommand(args: MoveNodeToWorkspaceCmdArgs(workspace: "S")),
                    LayoutCommand(args: LayoutCmdArgs(rawArgs: [], toggleBetween: [.h_tiles])),
                ],
            ),
        ])

        assertEquals(errors.descriptions, [
            "on-window-detected[2]: \'run\' is mandatory key",
        ])
    }

    func testParseOnWindowDetectedRegex() {
        let (config, errors) = parseConfig(
            """
            [[on-window-detected]]
                if.app-name-regex-substring = '^system settings$'
                run = []
            """,
        )
        XCTAssertTrue(config.onWindowDetected.singleOrNil()!.matcher.appNameRegexSubstring != nil)
        assertEquals(errors, [])
    }

    func testRegex() {
        var devNull: [String] = []
        XCTAssertTrue("System Settings".contains(parseCaseInsensitiveRegex("settings").getOrNil(appendErrorTo: &devNull)!))
        XCTAssertTrue(!"System Settings".contains(parseCaseInsensitiveRegex("^settings^").getOrNil(appendErrorTo: &devNull)!))
    }

    func testParseGaps() {
        let (config, errors1) = parseConfig(
            """
            [gaps]
                inner.horizontal = 10
                inner.vertical = [{ monitor."main" = 1 }, { monitor."secondary" = 2 }, 5]
                outer.left = 12
                outer.bottom = 13
                outer.top = [{ monitor."built-in" = 3 }, { monitor."secondary" = 4 }, 6]
                outer.right = [{ monitor.2 = 7 }, 8]
            """,
        )
        assertEquals(errors1, [])
        assertEquals(
            config.gaps,
            Gaps(
                inner: .init(
                    vertical: .perMonitor(
                        [PerMonitorValue(description: .main, value: 1), PerMonitorValue(description: .secondary, value: 2)],
                        default: 5,
                    ),
                    horizontal: .constant(10),
                ),
                outer: .init(
                    left: .constant(12),
                    bottom: .constant(13),
                    top: .perMonitor(
                        [
                            PerMonitorValue(description: .caseSensitivePattern("built-in")!, value: 3),
                            PerMonitorValue(description: .secondary, value: 4),
                        ],
                        default: 6,
                    ),
                    right: .perMonitor([PerMonitorValue(description: .sequenceNumber(2), value: 7)], default: 8),
                ),
            ),
        )

        let (_, errors2) = parseConfig(
            """
            [gaps]
                inner.horizontal = [true]
                inner.vertical = [{ foo.main = 1 }, { monitor = { foo = 2, bar = 3 } }, 1]
            """,
        )
        assertEquals(errors2.descriptions, [
            "gaps.inner.horizontal: The last item in the array must be of type Int",
            "gaps.inner.vertical[0]: The table is expected to have a single key \'monitor\'",
            "gaps.inner.vertical[1].monitor: The table is expected to have a single key",
        ])
    }

    func testParseKeyMapping() {
        let (config, errors) = parseConfig(
            """
            [key-mapping.key-notation-to-key-code]
                q = 'q'
                unicorn = 'u'

            [mode.main.binding]
                option-unicorn = 'workspace wonderland'
            """,
        )
        assertEquals(errors.descriptions, [])
        assertEquals(config.keyMapping, KeyMapping(preset: .qwerty, rawKeyNotationToKeyCode: [
            "q": .q,
            "unicorn": .u,
        ]))
        let binding = HotkeyBinding(.option, .u, [WorkspaceCommand(args: WorkspaceCmdArgs(target: .direct(.parse("wonderland").getOrDie())))])
        assertEquals(config.modes[mainModeId]?.bindings[binding.descriptionWithKeyCode], binding)

        let (_, errors1) = parseConfig(
            """
            [key-mapping.key-notation-to-key-code]
                q = 'qw'
                ' f' = 'f'
            """,
        )
        assertEquals(errors1.descriptions, [
            "key-mapping.key-notation-to-key-code: ' f' is invalid key notation",
            "key-mapping.key-notation-to-key-code.q: 'qw' is invalid key code",
        ])

        let (dvorakConfig, dvorakErrors) = parseConfig(
            """
            key-mapping.preset = 'dvorak'
            """,
        )
        assertEquals(dvorakErrors, [])
        assertEquals(dvorakConfig.keyMapping, KeyMapping(preset: .dvorak, rawKeyNotationToKeyCode: [:]))
        assertEquals(dvorakConfig.keyMapping.resolve()["quote"], .q)
        let (colemakConfig, colemakErrors) = parseConfig(
            """
            key-mapping.preset = 'colemak'
            """,
        )
        assertEquals(colemakErrors, [])
        assertEquals(colemakConfig.keyMapping, KeyMapping(preset: .colemak, rawKeyNotationToKeyCode: [:]))
        assertEquals(colemakConfig.keyMapping.resolve()["f"], .e)
    }

    func testDisabledBindingRemovesDefault() {
        // Find a binding that exists in the default config
        let defaultBindings = defaultConfig.modes[mainModeId]!.bindings
        guard let (defaultKey, _) = defaultBindings.first else {
            XCTFail("Default config has no bindings")
            return
        }
        // Find the key notation for this binding from the default config
        let defaultBinding = defaultBindings[defaultKey]!

        let (config, errors) = parseConfig(
            """
            [mode.main.binding]
                \(defaultBinding.descriptionWithKeyNotation) = 'disabled'
            """,
        )
        assertEquals(errors, [])
        // The disabled binding should be removed
        XCTAssertNil(config.modes[mainModeId]?.bindings[defaultKey])
        // Other default bindings should still be present
        XCTAssertTrue(config.modes[mainModeId]!.bindings.count == defaultBindings.count - 1)
    }

    func testNoModeSectionInheritsDefaults() {
        let (config, errors) = parseConfig(
            """
            enable-normalization-flatten-containers = true
            """,
        )
        assertEquals(errors, [])
        assertEquals(config.modes[mainModeId]?.bindings, defaultConfig.modes[mainModeId]?.bindings)
    }

    func testInheritDefaultBindingsOffKeepsOnlyTheConfigBindings() {
        let (config, errors) = parseConfig(
            """
            inherit-default-bindings = false

            [mode.main.binding]
                option-h = 'focus right'
                option-j = 'disabled'

            [mode.resize.binding]
                minus = 'resize smart -50'
            """,
        )
        assertEquals(errors, [])
        let binding = HotkeyBinding(.option, .h, [FocusCommand.new(direction: .right)])
        // 'disabled' has no default to remove, so it must not register a key that swallows the keystroke
        assertEquals(config.modes[mainModeId]?.bindings, [binding.descriptionWithKeyCode: binding])
        // The default config's 'service' mode isn't inherited either
        assertEquals(config.modes.keys.sorted(), [mainModeId, "resize"])
    }

    func testInheritDefaultBindingsOffWithoutModesLeavesAnEmptyMainMode() {
        let (config, errors) = parseConfig("inherit-default-bindings = false")
        assertEquals(errors, [])
        assertEquals(config.modes, [mainModeId: .zero])
    }

    func testInheritDefaultBindingsOffAddsMainToOtherModes() {
        let (config, errors) = parseConfig(
            """
            inherit-default-bindings = false

            [mode.resize.binding]
                minus = 'resize smart -50'
            """,
        )
        assertEquals(errors, [])
        assertEquals(config.modes[mainModeId], .zero)
        assertEquals(config.modes["resize"]?.bindings.count, 1)
    }

    func testInheritDefaultBindingsOffKeepsWorkspacesShorthandBindings() {
        let (config, errors) = parseConfig(
            """
            inherit-default-bindings = false

            [workspaces.names]
                A = 'a'
            """,
        )
        assertEquals(errors, [])
        assertEquals(config.modes[mainModeId]?.bindings.values.map(\.descriptionWithKeyNotation).sorted(), ["option-a", "option-shift-a"])
    }

    func testInheritDefaultBindingsOnIsTheDefault() {
        let (config, errors) = parseConfig("inherit-default-bindings = true")
        assertEquals(errors, [])
        assertEquals(config.modes, defaultConfig.modes)
        assertTrue(Config().inheritDefaultBindings)
    }

    func testParseOneShotMode() {
        let (config, errors) = parseConfig(
            """
            [mode.window]
                one-shot = true
            [mode.window.binding]
                c = 'close'
            [mode.resize.binding]
                minus = 'resize smart -50'
            [mode.service]
                one-shot = true
            """,
        )
        assertEquals(errors, [])
        assertEquals(config.modes["window"]?.oneShot, true)
        assertEquals(config.modes["window"]?.bindings.count, 1)
        assertEquals(config.modes["resize"]?.oneShot, false)
        assertEquals(config.modes[mainModeId]?.oneShot, false)
        // A mode the defaults have too keeps its default bindings and takes the config's one-shot
        assertEquals(config.modes["service"]?.oneShot, true)
        assertEquals(config.modes["service"]?.bindings, defaultConfig.modes["service"]?.bindings)
    }

    func testOneShotSurvivesWithoutDefaultBindings() {
        let (config, errors) = parseConfig(
            """
            inherit-default-bindings = false
            [mode.window]
                one-shot = true
            [mode.window.binding]
                c = 'close'
                esc = 'disabled'
            """,
        )
        assertEquals(errors, [])
        assertEquals(config.modes["window"]?.oneShot, true)
        assertEquals(config.modes["window"]?.bindings.count, 1)
    }

    func testOneShotErrors() {
        let (_, errors) = parseConfig(
            """
            [mode.main]
                one-shot = true
            [mode.window]
                one-shot = 'yes'
            """,
        )
        assertEquals(errors.descriptions.sorted(), [
            "mode.main.one-shot: The 'main' mode can't be one-shot. A one-shot mode returns to 'main' after one binding",
            "mode.window.one-shot: Expected type is 'bool'. But actual type is 'string'",
        ])
    }

    func testParseModeHints() {
        assertTrue(parseConfig("").config.modeHints.enabled)
        let (config, errors) = parseConfig("mode-hints.enabled = false")
        assertEquals(errors, [])
        assertEquals(config.modeHints.enabled, false)
        assertEquals(parseConfig("mode-hints.delay = 1").errors.descriptions, ["mode-hints.delay: Unknown key"])
    }

    func testDefaultOnlyModeIsPreserved() {
        // Default config has 'service' mode. User only defines 'main'.
        let (config, errors) = parseConfig(
            """
            [mode.main.binding]
                option-h = 'focus left'
            """,
        )
        assertEquals(errors, [])
        XCTAssertNotNil(config.modes["service"])
    }

    func testUserBindingOverridesDefault() {
        // option-h is 'focus left' in the default config. Override it with 'focus right'.
        let (config, errors) = parseConfig(
            """
            [mode.main.binding]
                option-h = 'focus right'
            """,
        )
        assertEquals(errors, [])
        let binding = HotkeyBinding(.option, .h, [FocusCommand.new(direction: .right)])
        assertEquals(
            config.modes[mainModeId]?.bindings[binding.descriptionWithKeyCode],
            binding,
        )
        // Verify this is NOT the default 'focus left' command
        let defaultBinding = HotkeyBinding(.option, .h, [FocusCommand.new(direction: .left)])
        assertNotEquals(
            config.modes[mainModeId]?.bindings[binding.descriptionWithKeyCode],
            defaultBinding,
        )
    }

    func testMultipleDisabledBindings() {
        let defaultBindings = defaultConfig.modes[mainModeId]!.bindings
        // Disable option-h, option-j, option-k (all 'focus' bindings)
        let (config, errors) = parseConfig(
            """
            [mode.main.binding]
                option-h = 'disabled'
                option-j = 'disabled'
                option-k = 'disabled'
            """,
        )
        assertEquals(errors, [])
        let hBinding = HotkeyBinding(.option, .h, [FocusCommand.new(direction: .left)])
        let jBinding = HotkeyBinding(.option, .j, [FocusCommand.new(direction: .down)])
        let kBinding = HotkeyBinding(.option, .k, [FocusCommand.new(direction: .up)])
        // All three should be removed
        XCTAssertNil(config.modes[mainModeId]?.bindings[hBinding.descriptionWithKeyCode])
        XCTAssertNil(config.modes[mainModeId]?.bindings[jBinding.descriptionWithKeyCode])
        XCTAssertNil(config.modes[mainModeId]?.bindings[kBinding.descriptionWithKeyCode])
        // Remaining count should be exactly 3 less than default
        assertEquals(config.modes[mainModeId]!.bindings.count, defaultBindings.count - 3)
    }

    func testDisabledBindingRedeclaringAKeyIsReported() {
        for bindings in [
            ["cmd-shift-a = 'workspace X'", "shift-cmd-a = 'disabled'"],
            ["shift-cmd-a = 'disabled'", "cmd-shift-a = 'workspace X'"],
        ] {
            let (_, errors) = parseConfig(
                """
                [mode.main.binding]
                    \(bindings[0])
                    \(bindings[1])
                """,
            )
            assertEquals(errors.descriptions.count, 1)
            assertTrue(errors.descriptions.first?.hasSuffix("'cmd-shift-a' Binding redeclaration") == true)
        }
    }

    func testUserModeOverridesDefaultMode() {
        // Default service mode has 'esc = ['reload-config', 'mode main']' (two commands).
        // Override it with a single command.
        let defaultServiceBindings = defaultConfig.modes["service"]!.bindings
        let escKeyCode = HotkeyBinding([], .escape, []).descriptionWithKeyCode
        let defaultEscBinding = defaultServiceBindings[escKeyCode]!
        // Default esc binding should have 2 commands
        assertEquals(defaultEscBinding.commands.count, 2)

        let (config, errors) = parseConfig(
            """
            [mode.service.binding]
                esc = 'mode main'
            """,
        )
        assertEquals(errors, [])
        // User override should have only 1 command
        let overriddenBinding = config.modes["service"]?.bindings[escKeyCode]
        assertNotNil(overriddenBinding)
        assertEquals(overriddenBinding!.commands.count, 1)
    }

    func testPartialUserModePreservesOtherDefaultBindings() {
        // User defines only one binding in main mode. All other defaults remain.
        let defaultBindings = defaultConfig.modes[mainModeId]!.bindings
        let (config, errors) = parseConfig(
            """
            [mode.main.binding]
                option-h = 'focus right'
            """,
        )
        assertEquals(errors, [])
        // Total binding count should be the same as defaults (one overridden, none removed)
        assertEquals(config.modes[mainModeId]!.bindings.count, defaultBindings.count)
        // Verify option-l default binding still exists (not overridden)
        let lBinding = HotkeyBinding(.option, .l, [FocusCommand.new(direction: .right)])
        assertEquals(
            config.modes[mainModeId]?.bindings[lBinding.descriptionWithKeyCode],
            lBinding,
        )
    }

    func testQuickSwitcherBindingMustNotCollideWithModeBinding() {
        let (_, errors) = parseConfig(
            """
            [quick-switcher]
                binding = 'option-space'
            [mode.main.binding]
                option-space = 'exec-and-forget open -a Terminal'
            """,
        )
        assertEquals(
            errors.descriptions,
            ["quick-switcher.binding: 'option-space' is already bound in mode 'main'. Use 'disabled' or a different key for one of them"],
        )
    }

    func testDisabledQuickSwitcherMayShareItsKey() {
        let (_, errors) = parseConfig(
            """
            [quick-switcher]
                enabled = false
            [mode.main.binding]
                option-space = 'exec-and-forget open -a Terminal'
            """,
        )
        assertEquals(errors, [])
    }

    func testQuickSwitcherMayShareKeyWithSwitchedOffBinding() {
        let (_, errors) = parseConfig(
            """
            enable-keyboard-shortcuts = false
            [quick-switcher]
                binding = 'option-space'
            [mode.main.binding]
                option-space = 'exec-and-forget open -a Terminal'
            """,
        )
        assertEquals(errors, [])
    }

    func testDisabledBindingInUserOnlyModeIsDropped() {
        let (config, errors) = parseConfig(
            """
            [mode.main.binding]
                option-r = 'mode resize'
            [mode.resize.binding]
                minus = 'resize smart -50'
                equal = 'disabled'
                cmd-h = []
            """,
        )
        assertEquals(errors, [])
        let minus = HotkeyBinding([], .minus, [])
        let equal = HotkeyBinding([], .equal, [])
        let cmdH = HotkeyBinding(.command, .h, [])
        XCTAssertNotNil(config.modes["resize"]?.bindings[minus.descriptionWithKeyCode])
        XCTAssertNil(config.modes["resize"]?.bindings[equal.descriptionWithKeyCode])
        // `[]` is not the sentinel: it binds the key to nothing so macOS never sees it
        assertEquals(config.modes["resize"]?.bindings[cmdH.descriptionWithKeyCode], cmdH)
    }

    func testEmptyArrayBindingOverridesDefaultInsteadOfRemovingIt() {
        let defaultBinding = defaultConfig.modes[mainModeId]!.bindings.values.first!
        let (config, errors) = parseConfig(
            """
            [mode.main.binding]
                \(defaultBinding.descriptionWithKeyNotation) = []
            """,
        )
        assertEquals(errors, [])
        let binding = config.modes[mainModeId]?.bindings[defaultBinding.descriptionWithKeyCode]
        XCTAssertNotNil(binding)
        assertEquals(binding?.commands.isEmpty, true)
    }
}
