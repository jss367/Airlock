public enum CmdKind: String, CaseIterable, Equatable, Sendable {
    // Sorted

    case appLauncher = "app-launcher"

    case balanceSizes = "balance-sizes"
    case close
    case closeAllWindowsButCurrent = "close-all-windows-but-current"
    case config
    case debugWindows = "debug-windows"
    case enable
    case execAndForget = "exec-and-forget"
    case flashFocus = "flash-focus"
    case flattenWorkspaceTree = "flatten-workspace-tree"
    case focus
    case focusAttention = "focus-attention"
    case focusBackAndForth = "focus-back-and-forth"
    case focusMonitor = "focus-monitor"
    case fullscreen
    case joinWith = "join-with"
    case layout
    case listApps = "list-apps"
    case listExecEnvVars = "list-exec-env-vars"
    case listModes = "list-modes"
    case listMonitors = "list-monitors"
    case listWindows = "list-windows"
    case listWorkspaces = "list-workspaces"
    case macosNativeFullscreen = "macos-native-fullscreen"
    case macosNativeMinimize = "macos-native-minimize"
    case mode
    case move = "move"
    case moveMouse = "move-mouse"
    case moveNodeToMonitor = "move-node-to-monitor"
    case moveNodeToWorkspace = "move-node-to-workspace"
    case moveWorkspaceToMonitor = "move-workspace-to-monitor"
    case reloadConfig = "reload-config"
    case resize
    case split
    case subscribe
    case summonApp = "summon-app"
    case summonChrome = "summon-chrome"
    case summonWorkspace = "summon-workspace"
    case swap
    case triggerBinding = "trigger-binding"
    case volume
    case windowFrame = "window-frame"
    case workspace
    case workspaceBackAndForth = "workspace-back-and-forth"
    case sendBack = "send-back"
    case undoWindowAction = "undo-window-action"
    case workspaceOverview = "workspace-overview"
}

func initSubcommands() -> [String: any SubCommandParserProtocol] {
    var result: [String: any SubCommandParserProtocol] = [:]
    for kind in CmdKind.allCases {
        switch kind {
            case .appLauncher:
                result[kind.rawValue] = SubCommandParser(AppLauncherCmdArgs.init)
            case .balanceSizes:
                result[kind.rawValue] = SubCommandParser(BalanceSizesCmdArgs.init)
            case .close:
                result[kind.rawValue] = SubCommandParser(CloseCmdArgs.init)
            case .closeAllWindowsButCurrent:
                result[kind.rawValue] = SubCommandParser(CloseAllWindowsButCurrentCmdArgs.init)
            case .config:
                result[kind.rawValue] = SubCommandParser(parseConfigCmdArgs)
            case .debugWindows:
                result[kind.rawValue] = SubCommandParser(DebugWindowsCmdArgs.init)
            case .enable:
                result[kind.rawValue] = SubCommandParser(parseEnableCmdArgs)
            case .execAndForget:
                break // exec-and-forget is parsed separately
            case .flashFocus:
                result[kind.rawValue] = SubCommandParser(FlashFocusCmdArgs.init)
            case .flattenWorkspaceTree:
                result[kind.rawValue] = SubCommandParser(FlattenWorkspaceTreeCmdArgs.init)
            case .focus:
                result[kind.rawValue] = SubCommandParser(parseFocusCmdArgs)
            case .focusAttention:
                result[kind.rawValue] = SubCommandParser(FocusAttentionCmdArgs.init)
            case .focusBackAndForth:
                result[kind.rawValue] = SubCommandParser(FocusBackAndForthCmdArgs.init)
            case .focusMonitor:
                result[kind.rawValue] = SubCommandParser(parseFocusMonitorCmdArgs)
            case .fullscreen:
                result[kind.rawValue] = SubCommandParser(parseFullscreenCmdArgs)
            case .joinWith:
                result[kind.rawValue] = SubCommandParser(JoinWithCmdArgs.init)
            case .layout:
                result[kind.rawValue] = SubCommandParser(parseLayoutCmdArgs)
            case .listApps:
                result[kind.rawValue] = SubCommandParser(parseListAppsCmdArgs)
            case .listExecEnvVars:
                result[kind.rawValue] = SubCommandParser(ListExecEnvVarsCmdArgs.init)
            case .listModes:
                result[kind.rawValue] = SubCommandParser(parseListModesCmdArgs)
            case .listMonitors:
                result[kind.rawValue] = SubCommandParser(parseListMonitorsCmdArgs)
            case .listWindows:
                result[kind.rawValue] = SubCommandParser(parseListWindowsCmdArgs)
            case .listWorkspaces:
                result[kind.rawValue] = SubCommandParser(parseListWorkspacesCmdArgs)
            case .macosNativeFullscreen:
                result[kind.rawValue] = SubCommandParser(parseMacosNativeFullscreenCmdArgs)
            case .macosNativeMinimize:
                result[kind.rawValue] = SubCommandParser(MacosNativeMinimizeCmdArgs.init)
            case .mode:
                result[kind.rawValue] = SubCommandParser(ModeCmdArgs.init)
            case .move:
                result[kind.rawValue] = SubCommandParser(parseMoveCmdArgs)
                // deprecated
                result["move-through"] = SubCommandParser(parseMoveCmdArgs)
            case .moveMouse:
                result[kind.rawValue] = SubCommandParser(parseMoveMouseCmdArgs)
            case .moveNodeToMonitor:
                result[kind.rawValue] = SubCommandParser(parseMoveNodeToMonitorCmdArgs)
            case .moveNodeToWorkspace:
                result[kind.rawValue] = SubCommandParser(parseMoveNodeToWorkspaceCmdArgs)
            case .moveWorkspaceToMonitor:
                result[kind.rawValue] = SubCommandParser(parseWorkspaceToMonitorCmdArgs)
                // deprecated
                result["move-workspace-to-display"] = SubCommandParser(parseWorkspaceToMonitorCmdArgs)
            case .reloadConfig:
                result[kind.rawValue] = SubCommandParser(ReloadConfigCmdArgs.init)
            case .resize:
                result[kind.rawValue] = SubCommandParser(parseResizeCmdArgs)
            case .split:
                result[kind.rawValue] = SubCommandParser(parseSplitCmdArgs)
            case .subscribe:
                result[kind.rawValue] = SubCommandParser(parseSubscribeCmdArgs)
            case .summonApp:
                result[kind.rawValue] = SubCommandParser(SummonAppCmdArgs.init)
            case .summonChrome:
                result[kind.rawValue] = SubCommandParser(SummonChromeCmdArgs.init)
            case .summonWorkspace:
                result[kind.rawValue] = SubCommandParser(SummonWorkspaceCmdArgs.init)
            case .swap:
                result[kind.rawValue] = SubCommandParser(parseSwapCmdArgs)
            case .triggerBinding:
                result[kind.rawValue] = SubCommandParser(parseTriggerBindingCmdArgs)
            case .volume:
                result[kind.rawValue] = SubCommandParser(VolumeCmdArgs.init)
            case .windowFrame:
                result[kind.rawValue] = SubCommandParser(parseWindowFrameCmdArgs)
            case .workspace:
                result[kind.rawValue] = SubCommandParser(parseWorkspaceCmdArgs)
            case .workspaceBackAndForth:
                result[kind.rawValue] = SubCommandParser(WorkspaceBackAndForthCmdArgs.init)
            case .sendBack:
                result[kind.rawValue] = SubCommandParser(SendBackCmdArgs.init)
            case .undoWindowAction:
                result[kind.rawValue] = SubCommandParser(UndoWindowActionCmdArgs.init)
            case .workspaceOverview:
                result[kind.rawValue] = SubCommandParser(WorkspaceOverviewCmdArgs.init)
                // deprecated
                result["mission-control"] = SubCommandParser(WorkspaceOverviewCmdArgs.init)
        }
    }
    return result
}

extension CmdKind {
    /// Whether running this command can legitimately move focus.
    ///
    /// The socket server opens a "user initiated focus change" grace window before running a
    /// command so that the resulting macOS notifications aren't mistaken for focus stealing.
    /// Pure queries must not open that window: tools like status bars poll them once a second,
    /// which would keep the grace window open forever and disable `prevent-focus-stealing`.
    public var mayChangeFocus: Bool {
        switch self {
            case .config,
                 .debugWindows,
                 .listApps,
                 .listExecEnvVars,
                 .listModes,
                 .listMonitors,
                 .listWindows,
                 .listWorkspaces,
                 .subscribe:
                false
            case .appLauncher,
                 .balanceSizes,
                 .close,
                 .closeAllWindowsButCurrent,
                 .enable,
                 .execAndForget,
                 .flashFocus,
                 .flattenWorkspaceTree,
                 .focus,
                 .focusAttention,
                 .focusBackAndForth,
                 .focusMonitor,
                 .fullscreen,
                 .joinWith,
                 .layout,
                 .macosNativeFullscreen,
                 .macosNativeMinimize,
                 .mode,
                 .move,
                 .moveMouse,
                 .moveNodeToMonitor,
                 .moveNodeToWorkspace,
                 .moveWorkspaceToMonitor,
                 .reloadConfig,
                 .resize,
                 .split,
                 .summonApp,
                 .summonChrome,
                 .summonWorkspace,
                 .swap,
                 .triggerBinding,
                 .volume,
                 .windowFrame,
                 .workspace,
                 .workspaceBackAndForth,
                 .sendBack,
                 .undoWindowAction,
                 .workspaceOverview:
                true
        }
    }
}
