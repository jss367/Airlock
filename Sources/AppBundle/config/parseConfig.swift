import AppKit
import Common
import HotKey
import TOMLKit
import OrderedCollections

@MainActor
func readConfig(forceConfigUrl: URL? = nil) -> Result<(Config, URL), String> {
    let configUrl: URL
    if let forceConfigUrl {
        configUrl = forceConfigUrl
    } else {
        switch findCustomConfigUrl() {
            case .file(let url): configUrl = url
            case .noCustomConfigExists: configUrl = defaultConfigUrl
            case .ambiguousConfigError(let candidates):
                let msg = """
                    Ambiguous config error. Several configs found:
                    \(candidates.map(\.path).joined(separator: "\n"))
                    """
                return .failure(msg)
        }
    }
    let contents: String
    do {
        contents = try String(contentsOf: configUrl, encoding: .utf8)
    } catch {
        return .failure("Failed to read \(configUrl.path): \(error.localizedDescription)")
    }
    let (parsedConfig, errors) = parseConfig(contents)

    if errors.isEmpty {
        return .success((parsedConfig, configUrl))
    } else {
        let msg = """
            Failed to parse \(configUrl.absoluteURL.path)

            \(errors.map(\.description).joined(separator: "\n\n"))
            """
        return .failure(msg)
    }
}

enum TomlParseError: Error, CustomStringConvertible, Equatable {
    case semantic(_ backtrace: TomlBacktrace, _ message: String)
    case syntax(_ message: String)

    var description: String {
        return switch self {
            case .semantic(let backtrace, let message) where backtrace.description.isEmpty: message
            case .semantic(let backtrace, let message): "\(backtrace): \(message)"
            case .syntax(let message): message
        }
    }
}

typealias ParsedToml<T> = Result<T, TomlParseError>

extension ParserProtocol {
    func transformRawConfig(_ raw: S,
                            _ value: TOMLValueConvertible,
                            _ backtrace: TomlBacktrace,
                            _ errors: inout [TomlParseError]) -> S
    {
        if let value = parse(value, backtrace, &errors).getOrNil(appendErrorTo: &errors) {
            return raw.copy(keyPath, value)
        }
        return raw
    }
}

protocol ParserProtocol<S>: Sendable {
    associatedtype T
    associatedtype S where S: ConvenienceCopyable
    var keyPath: SendableWritableKeyPath<S, T> { get }
    var parse: @Sendable (TOMLValueConvertible, TomlBacktrace, inout [TomlParseError]) -> ParsedToml<T> { get }
}

struct Parser<S: ConvenienceCopyable, T>: ParserProtocol {
    let keyPath: SendableWritableKeyPath<S, T>
    let parse: @Sendable (TOMLValueConvertible, TomlBacktrace, inout [TomlParseError]) -> ParsedToml<T>

    init(_ keyPath: SendableWritableKeyPath<S, T>, _ parse: @escaping @Sendable (TOMLValueConvertible, TomlBacktrace, inout [TomlParseError]) -> T) {
        self.keyPath = keyPath
        self.parse = { raw, backtrace, errors -> ParsedToml<T> in .success(parse(raw, backtrace, &errors)) }
    }

    init(_ keyPath: SendableWritableKeyPath<S, T>, _ parse: @escaping @Sendable (TOMLValueConvertible, TomlBacktrace) -> ParsedToml<T>) {
        self.keyPath = keyPath
        self.parse = { raw, backtrace, _ -> ParsedToml<T> in parse(raw, backtrace) }
    }
}

private let keyMappingConfigRootKey = "key-mapping"
private let modeConfigRootKey = "mode"
private let persistentWorkspacesKey = "persistent-workspaces"
private let sharedWorkspacesKey = "shared-workspaces"
private let workspacesShorthandKey = "workspaces"

// For every new config option you add, think:
// 1. Does it make sense to have different value
// 2. Prefer commands and commands flags over toml options if possible
private let configParser: [String: any ParserProtocol<Config>] = [
    "workspace-hints": Parser(\.workspaceHints, parseWorkspaceHints),
    "workspace-nicknames": Parser(\.workspaceNicknames, parseWorkspaceNicknames),
    "workspace-icons": Parser(\.workspaceIcons, parseWorkspaceStrings),
    "workspace-colors": Parser(\.workspaceColors, parseWorkspaceColors),
    "app-behavior": Parser(\.appBehavior, parseAppBehavior),
    "app-workspaces": Parser(\.appWorkspaces, parseAppWorkspaces),
    "config-version": Parser(\.configVersion, parseConfigVersion),

    "after-login-command": Parser(\.afterLoginCommand, parseAfterLoginCommand),
    "after-startup-command": Parser(\.afterStartupCommand) { parseCommandOrCommands($0).toParsedToml($1) },

    "on-focus-changed": Parser(\.onFocusChanged) { parseCommandOrCommands($0).toParsedToml($1) },
    "on-mode-changed": Parser(\.onModeChanged) { parseCommandOrCommands($0).toParsedToml($1) },
    "on-focused-monitor-changed": Parser(\.onFocusedMonitorChanged) { parseCommandOrCommands($0).toParsedToml($1) },
    // "on-focused-workspace-changed": Parser(\.onFocusedWorkspaceChanged, { parseCommandOrCommands($0).toParsedToml($1) }),

    "enable-normalization-flatten-containers": Parser(\.enableNormalizationFlattenContainers, parseBool),
    "enable-normalization-opposite-orientation-for-nested-containers": Parser(\.enableNormalizationOppositeOrientationForNestedContainers, parseBool),

    "default-root-container-layout": Parser(\.defaultRootContainerLayout, parseLayout),
    "default-root-container-orientation": Parser(\.defaultRootContainerOrientation, parseDefaultContainerOrientation),

    "start-at-login": Parser(\.startAtLogin, parseBool),
    "auto-reload-config": Parser(\.autoReloadConfig, parseBool),
    "automatically-unhide-macos-hidden-apps": Parser(\.automaticallyUnhideMacosHiddenApps, parseBool),
    "focus-workspace-on-mouse-click": Parser(\.focusWorkspaceOnMouseClick, parseBool),
    "enable-workspace-app-switching": Parser(\.enableWorkspaceAppSwitching, parseBool),
    "enable-keyboard-shortcuts": Parser(\.enableKeyboardShortcuts, parseBool),
    "inherit-default-bindings": Parser(\.inheritDefaultBindings, parseBool),
    "enable-window-management": Parser(\.enableWindowManagement, parseBool),
    "tile-new-windows": Parser(\.tileNewWindows, parseBool),
    "prevent-focus-stealing": Parser(\.preventFocusStealing, parsePreventFocusStealing),
    "raycast-app-launches": Parser(\.raycastAppLaunches, parseBool),
    "app-switching-scope": Parser(\.appSwitchingScope, parseAppSwitchingScope),
    "accordion-padding": Parser(\.accordionPadding, parseInt),
    persistentWorkspacesKey: Parser(\.persistentWorkspaces, parseUniqueWorkspaceNames),
    sharedWorkspacesKey: Parser(\.sharedWorkspaces, parseUniqueWorkspaceNames),

    "exec": Parser(\.execConfig, parseExecConfig),

    "quick-switcher": Parser(\.quickSwitcher, parseQuickSwitcher),
    "focus-flash": Parser(\.focusFlash, parseFocusFlash),
    "mode-hints": Parser(\.modeHints, parseModeHints),
    multiMonitorTableKey: Parser(\.multiMonitor, parseMultiMonitor),
    "chrome": Parser(\.chrome, parseChrome),
    "links": Parser(\.links, parseLinks),

    keyMappingConfigRootKey: Parser(\.keyMapping, skipParsing(Config().keyMapping)), // Parsed manually
    modeConfigRootKey: Parser(\.modes, skipParsing(Config().modes)), // Parsed manually
    workspacesShorthandKey: Parser(\._workspacesShorthand, skipParsing(())), // Parsed manually

    "gaps": Parser(\.gaps, parseGaps),
    "workspace-to-monitor-force-assignment": Parser(\.workspaceToMonitorForceAssignment, parseWorkspaceToMonitorAssignment),
    "on-window-detected": Parser(\.onWindowDetected, parseOnWindowDetectedArray),

    // Deprecated
    "non-empty-workspaces-root-containers-layout-on-startup": Parser(\._nonEmptyWorkspacesRootContainersLayoutOnStartup, parseStartupRootContainerLayout),
    "indent-for-nested-containers-with-the-same-orientation": Parser(\._indentForNestedContainersWithTheSameOrientation, parseIndentForNestedContainersWithTheSameOrientation),
    "exec-on-workspace-change": Parser(\._execOnWorkspaceChange, parseExecOnWorkspaceChange),
]

extension ParsedCmd where T == any Command {
    fileprivate func toEither() -> Parsed<T> {
        return switch self {
            case .cmd(let a):
                a.info.allowInConfig
                    ? .success(a)
                    : .failure("Command '\(a.info.kind.rawValue)' cannot be used in config")
            case .help(let a): .failure(a)
            case .failure(let a): .failure(a)
        }
    }
}

extension Command {
    var isMacOsNativeCommand: Bool { // Problem ID-B6E178F2
        self is MacosNativeMinimizeCommand || self is MacosNativeFullscreenCommand
    }
}

func parseAfterLoginCommand(_ raw: TOMLValueConvertible, _ backtrace: TomlBacktrace) -> ParsedToml<[any Command]> {
    if let array = raw.array, array.count == 0 {
        return .success([])
    }
    let msg = "after-login-command is not supported. Use after-startup-command instead. Upstream rationale: https://github.com/nikitabobko/AeroSpace/issues/1482"
    return .failure(.semantic(backtrace, msg))
}

/// One command as a binding or a callback may run it: it must parse and be allowed in the config
func parseConfigCommand(_ raw: String) -> Parsed<any Command> { parseCommand(raw).toEither() }

/// The rules for a list of commands as a whole, on top of each command being valid on its own
func checkCommandSequence(_ commands: [any Command]) -> Parsed<[any Command]> {
    commands.dropLast().contains(where: { $0.isMacOsNativeCommand })
        ? .failure("macos-native-* commands are only allowed to be the last commands in the list")
        : .success(commands)
}

func parseCommandOrCommands(_ raw: TOMLValueConvertible) -> Parsed<[any Command]> {
    if let rawString = raw.string {
        return parseCommand(rawString).toEither().map { [$0] }
    } else if let rawArray = raw.array {
        let commands: Parsed<[any Command]> = (0 ..< rawArray.count).mapAllOrFailure { index in
            let rawString: String = rawArray[index].string ?? expectedActualTypeError(expected: .string, actual: rawArray[index].type)
            return parseCommand(rawString).toEither()
        }
        return commands.flatMap(checkCommandSequence)
    } else {
        return .failure(expectedActualTypeError(expected: [.string, .array], actual: raw.type))
    }
}

@MainActor func parseConfig(_ rawToml: String, mergeWithDefaults: Bool = true) -> (config: Config, errors: [TomlParseError]) {
    let rawTable: TOMLTable
    do {
        rawTable = try TOMLTable(string: rawToml)
    } catch let e as TOMLParseError {
        return (defaultConfig, [.syntax(e.debugDescription)])
    } catch let e {
        return (defaultConfig, [.syntax(e.localizedDescription)])
    }

    var errors: [TomlParseError] = []

    var config = rawTable.parseTable(Config(), configParser, .emptyRoot, &errors)

    if let mapping = rawTable[keyMappingConfigRootKey].flatMap({ parseKeyMapping($0, .rootKey(keyMappingConfigRootKey), &errors) }) {
        config.keyMapping = mapping
    }

    if config.quickSwitcher.enabled {
        let backtrace: TomlBacktrace = .rootKey("quick-switcher") + .key("binding")
        if case .failure(let error) = parseBinding(config.quickSwitcher.binding, backtrace, config.keyMapping.resolve()) {
            errors.append(error)
        }
    }

    // Expand [workspaces] shorthand into persistent-workspaces and mode bindings
    if let workspacesRaw = rawTable[workspacesShorthandKey] {
        expandWorkspacesShorthand(workspacesRaw, rawTable, &config, &errors)
    }

    // Parse modeConfigRootKey after keyMappingConfigRootKey
    let userModes = rawTable[modeConfigRootKey].flatMap { parseModes($0, .rootKey(modeConfigRootKey), &errors, config.keyMapping.resolve()) }
    if !mergeWithDefaults {
        if let userModes { config.modes = userModes }
    } else if config.inheritDefaultBindings {
        // Re-parse default config modes using the user's key mapping so that
        // descriptionWithKeyCode values match when merging (important for non-qwerty layouts)
        let resolvedDefaultModes = resolveDefaultModes(with: config.keyMapping.resolve())
        config.modes = userModes.map { mergeModesWithDefaults(userModes: $0, defaultModes: resolvedDefaultModes) } ?? resolvedDefaultModes
    } else {
        config.modes = modesWithoutDefaults(userModes: userModes ?? [:])
    }

    // Validate that 'main' mode exists after merging
    if !config.modes.keys.contains(mainModeId) {
        errors += [.semantic(.rootKey(modeConfigRootKey), "Please specify '\(mainModeId)' mode")]
    }
    if config.modes[mainModeId]?.oneShot == true {
        let backtrace: TomlBacktrace = .rootKey(modeConfigRootKey) + .key(mainModeId) + .key("one-shot")
        errors += [.semantic(backtrace, "The '\(mainModeId)' mode can't be one-shot. A one-shot mode returns to '\(mainModeId)' after one binding")]
    }

    // The quick-switcher hotkey is registered globally, so it must not collide with any mode binding.
    // The HotKey library ignores registration failures, so a collision would otherwise be silent.
    // Bindings switched off by a feature switch are never registered, so they can't collide
    if config.quickSwitcher.enabled,
       case .success(let (modifiers, key)) = parseBinding(config.quickSwitcher.binding, .emptyRoot, config.keyMapping.resolve())
    {
        let combo = HotkeyBinding(modifiers, key, [], descriptionWithKeyNotation: config.quickSwitcher.binding).descriptionWithKeyCode
        for modeName in config.modes.keys.sorted() where config.modes[modeName].map({ activeBindings($0.bindings, config)[combo] != nil }) == true {
            let backtrace: TomlBacktrace = .rootKey("quick-switcher") + .key("binding")
            errors += [.semantic(backtrace, "'\(config.quickSwitcher.binding)' is already bound in mode '\(modeName)'. Use 'disabled' or a different key for one of them")]
        }
    }

    if config.configVersion <= 1 {
        if rawTable.contains(key: persistentWorkspacesKey) {
            errors += [.semantic(.rootKey(persistentWorkspacesKey), "This config option is only available since 'config-version = 2'")]
        }
        config.persistentWorkspaces = (config.modes.values.lazy
            .flatMap { (mode: Mode) -> [HotkeyBinding] in Array(mode.bindings.values) }
            .flatMap { (binding: HotkeyBinding) -> [String] in
                binding.commands.filterIsInstance(of: WorkspaceCommand.self).compactMap { $0.args.target.val.workspaceNameOrNil()?.raw } +
                    binding.commands.filterIsInstance(of: MoveNodeToWorkspaceCommand.self).compactMap { $0.args.target.val.workspaceNameOrNil()?.raw }
            }
            + (config.workspaceToMonitorForceAssignment).keys)
            .toOrderedSet()
    }
    // A shared workspace is reachable from every workspace, so it has to exist even when it's empty
    config.persistentWorkspaces = config.persistentWorkspaces.union(config.sharedWorkspaces)

    if config.enableNormalizationFlattenContainers {
        let containsSplitCommand = config.modes.values.lazy.flatMap { $0.bindings.values }
            .flatMap { $0.commands }
            .contains { $0 is SplitCommand }
        if containsSplitCommand {
            errors += [.semantic(
                .emptyRoot,
                """
                The config contains:
                1. usage of 'split' command
                2. enable-normalization-flatten-containers = true
                These two settings don't play nicely together. 'split' command has no effect when enable-normalization-flatten-containers is disabled.

                My recommendation: keep the normalizations enabled, and prefer 'join-with' over 'split'.
                """,
            )]
        }
    }
    return (config, errors)
}

func parseIndentForNestedContainersWithTheSameOrientation(
    _ _: TOMLValueConvertible,
    _ backtrace: TomlBacktrace,
) -> ParsedToml<Void> {
    let msg = "Deprecated. Please drop it from the config. Upstream rationale: https://github.com/nikitabobko/AeroSpace/issues/96"
    return .failure(.semantic(backtrace, msg))
}

func parseExecOnWorkspaceChange(
    _ _: TOMLValueConvertible,
    _ backtrace: TomlBacktrace,
) -> ParsedToml<Void> {
    let msg = "Deprecated. exec-on-workspace-change is no longer supported. Use 'on-focus-changed' callback instead"
    return .failure(.semantic(backtrace, msg))
}

func parseConfigVersion(_ raw: TOMLValueConvertible, _ backtrace: TomlBacktrace) -> ParsedToml<Int> {
    let min = 1
    let max = 2
    return parseInt(raw, backtrace)
        .filter(.semantic(backtrace, "Must be in [\(min), \(max)] range")) { (min ... max).contains($0) }
}

func parseInt(_ raw: TOMLValueConvertible, _ backtrace: TomlBacktrace) -> ParsedToml<Int> {
    raw.int.orFailure(expectedActualTypeError(expected: .int, actual: raw.type, backtrace))
}

func parseString(_ raw: TOMLValueConvertible, _ backtrace: TomlBacktrace) -> ParsedToml<String> {
    raw.string.orFailure(expectedActualTypeError(expected: .string, actual: raw.type, backtrace))
}

func parseSimpleType<T>(_ raw: TOMLValueConvertible) -> T? {
    (raw.int as? T) ?? (raw.string as? T) ?? (raw.bool as? T)
}

extension TOMLValueConvertible {
    func unwrapTableWithSingleKey(expectedKey: String? = nil, _ backtrace: inout TomlBacktrace) -> ParsedToml<(key: String, value: TOMLValueConvertible)> {
        guard let table else {
            return .failure(expectedActualTypeError(expected: .table, actual: type, backtrace))
        }
        let singleKeyError: TomlParseError = .semantic(
            backtrace,
            expectedKey != nil
                ? "The table is expected to have a single key '\(expectedKey.orDie())'"
                : "The table is expected to have a single key",
        )
        guard let (actualKey, value): (String, TOMLValueConvertible) = table.count == 1 ? table.first : nil else {
            return .failure(singleKeyError)
        }
        if expectedKey != nil && expectedKey != actualKey {
            return .failure(singleKeyError)
        }
        backtrace = backtrace + .key(actualKey)
        return .success((actualKey, value))
    }
}

func parseTomlArray(_ raw: TOMLValueConvertible, _ backtrace: TomlBacktrace) -> ParsedToml<TOMLArray> {
    raw.array.orFailure(expectedActualTypeError(expected: .array, actual: raw.type, backtrace))
}

func parseTable<T: ConvenienceCopyable>(
    _ raw: TOMLValueConvertible,
    _ initial: T,
    _ fieldsParser: [String: any ParserProtocol<T>],
    _ backtrace: TomlBacktrace,
    _ errors: inout [TomlParseError],
) -> T {
    guard let table = raw.table else {
        errors.append(expectedActualTypeError(expected: .table, actual: raw.type, backtrace))
        return initial
    }
    return table.parseTable(initial, fieldsParser, backtrace, &errors)
}

private func parseStartupRootContainerLayout(_ raw: TOMLValueConvertible, _ backtrace: TomlBacktrace) -> ParsedToml<Void> {
    parseString(raw, backtrace)
        .filter(.semantic(backtrace, "'non-empty-workspaces-root-containers-layout-on-startup' is deprecated. Please drop it from your config")) { raw in raw == "smart" }
        .map { _ in () }
}

private func parseLayout(_ raw: TOMLValueConvertible, _ backtrace: TomlBacktrace) -> ParsedToml<Layout> {
    parseString(raw, backtrace)
        .flatMap { $0.parseLayout().orFailure(.semantic(backtrace, "Can't parse layout '\($0)'")) }
}

private func skipParsing<T: Sendable>(_ value: T) -> @Sendable (_ raw: TOMLValueConvertible, _ backtrace: TomlBacktrace) -> ParsedToml<T> {
    { _, _ in .success(value) }
}

private func parseUniqueWorkspaceNames(_ raw: TOMLValueConvertible, _ backtrace: TomlBacktrace) -> ParsedToml<OrderedSet<String>> {
    parseWorkspaceNames(raw, backtrace)
        .flatMap { arr in
            let set = arr.toOrderedSet()
            return set.count == arr.count ? .success(set) : .failure(.semantic(backtrace, "Contains duplicated workspace names"))
        }
}

/// Expands the `[workspaces]` shorthand table into persistent-workspaces and auto-generated
/// keybindings in the main mode.
///
/// Config format:
/// ```toml
/// [workspaces]
/// focus-modifier = "option"           # optional, default "option"
/// move-modifier = "option-shift"      # optional, default "option-shift"
///
/// [workspaces.names]
/// 1 = "1"        # workspace name = key to bind
/// 2 = "2"
/// A = "a"
/// B = "b"
/// Mail = "m"     # workspace "Mail" bound to key "m"
/// ```
private func expandWorkspacesShorthand(
    _ raw: TOMLValueConvertible,
    _ rawTable: TOMLTable,
    _ config: inout Config,
    _ errors: inout [TomlParseError],
) {
    let backtrace = TomlBacktrace.rootKey(workspacesShorthandKey)
    guard let table = raw.table else {
        errors += [expectedActualTypeError(expected: .table, actual: raw.type, backtrace)]
        return
    }

    func modifier(_ key: String, default defaultValue: String) -> String {
        guard let raw = table[key] else { return defaultValue }
        return parseString(raw, backtrace + .key(key)).getOrNil(appendErrorTo: &errors) ?? defaultValue
    }
    let focusModifier = modifier("focus-modifier", default: "option")
    let followModifier = table["move-and-follow-modifier"].flatMap {
        parseString($0, backtrace + .key("move-and-follow-modifier")).getOrNil(appendErrorTo: &errors)
    }
    let moveModifier = modifier("move-modifier", default: "option-shift")

    guard let namesRaw = table["names"] else {
        errors += [.semantic(backtrace, "'names' subtable is required in [workspaces]")]
        return
    }
    guard let namesTable = namesRaw.table else {
        errors += [expectedActualTypeError(expected: .table, actual: namesRaw.type, backtrace + .key("names"))]
        return
    }

    var workspaceNames: OrderedSet<String> = []

    // Get or create the mode.main.binding table in the raw TOML
    let modeTable = rawTable[modeConfigRootKey]?.table ?? TOMLTable()
    let mainModeTable = modeTable[mainModeId]?.table ?? TOMLTable()
    let bindingTable = mainModeTable["binding"]?.table ?? TOMLTable()

    // Compare bindings by what they parse to, so 'shift-option-a' and 'option-shift-a' count as the same key
    let mapping = config.keyMapping.resolve()
    func normalized(_ binding: String) -> String {
        switch parseBinding(binding, backtrace, mapping) {
            case .success(let (modifiers, key)): modifiers.isEmpty ? key.toString() : modifiers.toString() + "-" + key.toString()
            case .failure: binding
        }
    }
    var boundKeys = Set(bindingTable.map { normalized($0.0) })

    for (workspaceName, keyRaw) in namesTable {
        let entryBacktrace = backtrace + .key("names") + .key(workspaceName)
        guard let key = keyRaw.string else {
            errors += [expectedActualTypeError(expected: .string, actual: keyRaw.type, entryBacktrace)]
            continue
        }

        if case .failure(let reason) = WorkspaceName.parse(workspaceName) {
            errors.append(.semantic(entryBacktrace, reason))
            continue
        }
        workspaceNames.append(workspaceName)

        // Generate focus binding: e.g. "option-a" = "workspace A"
        let focusBinding = "\(focusModifier)-\(key)"
        if boundKeys.insert(normalized(focusBinding)).inserted {
            bindingTable[focusBinding] = "workspace \(workspaceName)"
        }

        // Generate move binding: e.g. "option-shift-a" = "move-node-to-workspace A"
        let moveBinding = "\(moveModifier)-\(key)"
        if boundKeys.insert(normalized(moveBinding)).inserted {
            bindingTable[moveBinding] = "move-node-to-workspace \(workspaceName)"
        }
        if let followModifier {
            let binding = "\(followModifier)-\(key)"
            if boundKeys.insert(normalized(binding)).inserted {
                bindingTable[binding] = "move-node-to-workspace --focus-follows-window \(workspaceName)"
            }
        }
    }

    // Write the bindings back into the raw TOML table so parseModes picks them up
    mainModeTable["binding"] = bindingTable
    modeTable[mainModeId] = mainModeTable
    rawTable[modeConfigRootKey] = modeTable

    // Merge into persistent workspaces
    config.persistentWorkspaces = config.persistentWorkspaces.union(workspaceNames)

    // Validate no unknown keys in [workspaces]
    let knownKeys: Set<String> = ["focus-modifier", "move-modifier", "move-and-follow-modifier", "names"]
    for (key, _) in table where !knownKeys.contains(key) {
        errors += [unknownKeyError(backtrace + .key(key))]
    }
}

/// Re-parse the default config's mode bindings using a specific key mapping.
/// This ensures that descriptionWithKeyCode values match the user's layout when merging.
@MainActor private func resolveDefaultModes(with mapping: [String: Key]) -> [String: Mode] {
    // If the mapping matches qwerty (the default), just return the pre-parsed defaults
    if mapping == getKeysPreset(.qwerty) {
        return defaultConfig.modes
    }
    // Re-parse the default config TOML with the user's key mapping
    let defaultToml = Result { try String(contentsOf: defaultConfigUrl, encoding: .utf8) }.getOrDie()
    let rawTable: TOMLTable
    do {
        rawTable = try TOMLTable(string: defaultToml)
    } catch {
        return defaultConfig.modes
    }
    var errors: [TomlParseError] = []
    if let modes = rawTable["mode"].flatMap({ parseModes($0, .rootKey("mode"), &errors, mapping) }) {
        return modes
    }
    return defaultConfig.modes
}

private func parseWorkspaceNames(_ raw: TOMLValueConvertible, _ backtrace: TomlBacktrace) -> ParsedToml<[String]> {
    parseTomlArray(raw, backtrace)
        .flatMap { arr in
            arr.enumerated().mapAllOrFailure { (index, elem) in
                let path = backtrace + .index(index)
                return parseString(elem, path).flatMap { WorkspaceName.parse($0).toParsedToml(path).map(\.raw) }
            }
        }
}

private func parseDefaultContainerOrientation(_ raw: TOMLValueConvertible, _ backtrace: TomlBacktrace) -> ParsedToml<DefaultContainerOrientation> {
    parseString(raw, backtrace).flatMap {
        DefaultContainerOrientation(rawValue: $0)
            .orFailure(.semantic(backtrace, "Can't parse default container orientation '\($0)'"))
    }
}

extension Parsed where Failure == String {
    func toParsedToml(_ backtrace: TomlBacktrace) -> ParsedToml<Success> {
        mapError { .semantic(backtrace, $0) }
    }
}

func parseBool(_ raw: TOMLValueConvertible, _ backtrace: TomlBacktrace) -> ParsedToml<Bool> {
    raw.bool.orFailure(expectedActualTypeError(expected: .bool, actual: raw.type, backtrace))
}

func parsePreventFocusStealing(_ raw: TOMLValueConvertible, _ backtrace: TomlBacktrace) -> ParsedToml<PreventFocusStealingMode> {
    parseString(raw, backtrace).flatMap {
        PreventFocusStealingMode(rawValue: $0)
            .orFailure(.semantic(backtrace, "Can't parse prevent-focus-stealing '\($0)'. Expected: off|cross-workspace|always"))
    }
}

func parseAppSwitchingScope(_ raw: TOMLValueConvertible, _ backtrace: TomlBacktrace) -> ParsedToml<AppSwitchingScope> {
    parseString(raw, backtrace).flatMap {
        AppSwitchingScope(rawValue: $0)
            .orFailure(.semantic(backtrace, "Can't parse app-switching-scope '\($0)'. Expected: workspace|visible|all"))
    }
}

struct TomlBacktrace: CustomStringConvertible, Equatable {
    private var path: [TomlBacktraceItem] = []
    private init(_ path: [TomlBacktraceItem]) {
        check(path.first?.isKey != false, "Tried to construct invalid TOML path: \(path)")
        self.path = path
    }

    static func rootKey(_ key: String) -> Self { .init([.key(key)]) }
    static let emptyRoot: Self = .init([])

    var description: String {
        var result = ""
        for (i, elem) in path.enumerated() {
            switch elem {
                case .key(let rootKey) where i == 0: result += rootKey
                case .key(let key): result += ".\(key)"
                case .index(let index): result += "[\(index)]"
            }
        }
        return result
    }

    var isRootKey: Bool { path.singleOrNil().map(\.isKey) == true }

    static func + (lhs: Self, rhs: TomlBacktraceItem) -> Self {
        var result = lhs
        result.path += [rhs]
        return result
    }
}

enum TomlBacktraceItem: Equatable {
    case key(String)
    case index(Int)

    var isKey: Bool {
        switch self {
            case .key: true
            case .index: false
        }
    }
}

extension TOMLTable {
    func parseTable<T: ConvenienceCopyable>(
        _ initial: T,
        _ fieldsParser: [String: any ParserProtocol<T>],
        _ backtrace: TomlBacktrace,
        _ errors: inout [TomlParseError],
    ) -> T {
        var raw = initial

        for (key, value) in self {
            let backtrace: TomlBacktrace = backtrace + .key(key)
            if let parser = fieldsParser[key] {
                raw = parser.transformRawConfig(raw, value, backtrace, &errors)
            } else {
                errors.append(unknownKeyError(backtrace))
            }
        }

        return raw
    }
}

func unknownKeyError(_ backtrace: TomlBacktrace) -> TomlParseError {
    .semantic(backtrace, backtrace.isRootKey ? "Unknown top-level key" : "Unknown key")
}

func expectedActualTypeError(expected: TOMLType, actual: TOMLType, _ backtrace: TomlBacktrace) -> TomlParseError {
    .semantic(backtrace, expectedActualTypeError(expected: expected, actual: actual))
}

func expectedActualTypeError(expected: [TOMLType], actual: TOMLType, _ backtrace: TomlBacktrace) -> TomlParseError {
    .semantic(backtrace, expectedActualTypeError(expected: expected, actual: actual))
}
