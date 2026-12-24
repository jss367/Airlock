import AppKit
import Common
import HotKey
import OrderedCollections

func getDefaultConfigUrlFromProject() -> URL {
    var url = URL(filePath: #filePath)
    check(FileManager.default.fileExists(atPath: url.path))
    while !FileManager.default.fileExists(atPath: url.appending(component: ".git").path) {
        url.deleteLastPathComponent()
    }
    let projectRoot: URL = url
    return projectRoot.appending(component: "docs/config-examples/default-config.toml")
}

var defaultConfigUrl: URL {
    if isUnitTest {
        return getDefaultConfigUrlFromProject()
    } else {
        return Bundle.main.url(forResource: "default-config", withExtension: "toml")
            // Useful for debug builds that are not app bundles
            ?? getDefaultConfigUrlFromProject()
    }
}
@MainActor let defaultConfig: Config = {
    let parsedConfig = parseConfig(Result { try String(contentsOf: defaultConfigUrl, encoding: .utf8) }.getOrDie(), mergeWithDefaults: false)
    if !parsedConfig.errors.isEmpty {
        die("Can't parse default config: \(parsedConfig.errors)")
    }
    return parsedConfig.config
}()
@MainActor var config: Config = defaultConfig
@MainActor var configUrl: URL = defaultConfigUrl

struct Config: ConvenienceCopyable {
    var configVersion: Int = 1
    var afterLoginCommand: [any Command] = []
    var afterStartupCommand: [any Command] = []
    var _indentForNestedContainersWithTheSameOrientation: Void = ()
    var enableNormalizationFlattenContainers: Bool = true
    var _nonEmptyWorkspacesRootContainersLayoutOnStartup: Void = ()
    var _execOnWorkspaceChange: Void = ()
    var _workspacesShorthand: Void = () // [workspaces] is expanded manually after the table is parsed
    var defaultRootContainerLayout: Layout = .tiles
    var defaultRootContainerOrientation: DefaultContainerOrientation = .auto
    var startAtLogin: Bool = false
    var autoReloadConfig: Bool = false
    var automaticallyUnhideMacosHiddenApps: Bool = false
    var focusWorkspaceOnMouseClick: Bool = true
    var enableWorkspaceAppSwitching: Bool = true
    var enableKeyboardShortcuts: Bool = true
    var inheritDefaultBindings: Bool = true
    var enableWindowManagement: Bool = true
    var tileNewWindows: Bool = true
    var preventFocusStealing: PreventFocusStealingMode = .crossWorkspace
    var raycastAppLaunches: Bool = false
    var appSwitchingScope: AppSwitchingScope = .workspace
    var accordionPadding: Int = 30
    var enableNormalizationOppositeOrientationForNestedContainers: Bool = true
    var persistentWorkspaces: OrderedSet<String> = []
    var sharedWorkspaces: OrderedSet<String> = []

    var workspaceHints: [String: String] = [:]
    var workspaceNicknames: [String: String] = [:]
    var workspaceIcons: [String: String] = [:]
    var workspaceColors: [String: String] = [:]
    var appBehavior: [String: AppBehavior] = [:]
    var appWorkspaces: [String: String] = [:]
    var keyMapping = KeyMapping()
    var execConfig: ExecConfig = ExecConfig()
    var quickSwitcher: QuickSwitcherSettings = .default
    var focusFlash: FocusFlashSettings = .default
    var modeHints: ModeHintsSettings = .default
    var multiMonitor: MultiMonitorSettings = .default
    var chrome = ChromeSettings()
    var links: LinksSettings = .default

    var onFocusChanged: [any Command] = []
    // var onFocusedWorkspaceChanged: [any Command] = []
    var onFocusedMonitorChanged: [any Command] = []

    var gaps: Gaps = .zero
    var workspaceToMonitorForceAssignment: [String: [MonitorDescription]] = [:]
    var modes: [String: Mode] = [:]
    var onWindowDetected: [WindowDetectedCallback] = []
    var onModeChanged: [any Command] = []
}

enum DefaultContainerOrientation: String {
    case horizontal, vertical, auto
}

enum PreventFocusStealingMode: String, CaseIterable {
    /// Don't prevent focus stealing (original AeroSpace behavior)
    case off
    /// Prevent apps from stealing focus to a different workspace (default)
    case crossWorkspace = "cross-workspace"
    /// Prevent all uninitiated focus changes (aggressive)
    case always
}

/// Which windows the app switching keys (`focus app-next` and `focus same-app-next`, and their
/// `prev` twins) cycle through
enum AppSwitchingScope: String, CaseIterable, Sendable {
    /// The focused workspace and the `shared-workspaces` (default)
    case workspace
    /// The workspaces shown on a monitor and the `shared-workspaces`
    case visible
    /// Every workspace. Picking a window on another workspace switches to that workspace
    case all
}
