import AppKit
import Common
import Foundation

// NSWorkspace passes our environment to newly launched apps. An Electron-based
// launcher can leave this flag set, making other Electron apps run as Node.js.
func clearInheritedElectronMode() {
    unsetenv("ELECTRON_RUN_AS_NODE")
}

@MainActor public func initAppBundle() {
    clearInheritedElectronMode()
    Task {
        await withErrorReporting("Starting Airlock", userMessage: "Airlock could not finish starting. Try quitting and reopening it.") {
            try await initAppBundleImpl()
        }
    }
}

@MainActor private func initAppBundleImpl() async throws {
    initTerminationHandler()
    isCli = false
    initServerArgs()
    startEventLog()
    if isDebug {
        await toggleReleaseServerIfDebug(.off)
        interceptTermination(SIGINT)
        interceptTermination(SIGKILL)
    }
    // Before the Accessibility wait, so that a release that can't get past it can still be updated
    UpdateChecker.shared.start()
    // Before the config registers hotkeys, which may switch the native app switcher off
    restoreNativeAppSwitcherKeysOnExit()
    // Before the config registers hotkeys. Until access is granted their commands can't work
    try await checkAccessibilityPermissions()
    if try await !reloadConfig() {
        var out = ""
        check(
            try await loadDefaultConfigAfterFailure(userConfigUrl: findCustomConfigUrl().urlOrNil, stdout: &out),
            """
            Can't load default config. Your installation is probably corrupted.
            Please don't modify '\(defaultConfigUrl)'

            \(out)
            """,
        )
    }

    showWelcomeWindowAtStartupIfNeeded()
    startUnixSocketServer()
    GlobalObserver.initObserver()
    registerQuickSwitcherHotkey()
    Workspace.garbageCollectUnusedWorkspaces() // init workspaces
    _ = Workspace.all.first?.focusWorkspace()
    loadSavedWorkspaceState()
    try await runRefreshSessionBlocking(.startup, layoutWorkspaces: false)
    try await runLightSession(.startup, .startup) {
        if !finishRestoringSavedWorkspaces() {
            smartLayoutAtStartup()
        }
        _ = try await config.afterStartupCommand.runCmdSeq(.defaultEnv, .emptyStdin)
    }
    startWorkspaceCheckpoints()
    startOpeningLinks()
}

@MainActor
private func smartLayoutAtStartup() {
    let workspace = focus.workspace
    let root = workspace.rootTilingContainer
    if root.children.count <= 3 {
        root.layout = .tiles
    } else {
        root.layout = .accordion
    }
}

@TaskLocal
var _isStartup: Bool? = false
var isStartup: Bool { _isStartup ?? dieT("isStartup is not initialized") }

struct ServerArgs: Sendable {
    var configLocation: String? = nil
    var isReadOnly: Bool = false
}

private let serverHelp = """
    USAGE: \(CommandLine.arguments.first ?? "Airlock.app/Contents/MacOS/Airlock") [<options>]

    OPTIONS:
      -h, --help              Print help
      -v, --version           Print Airlock.app version
      --config-path <path>    Config path. It will take priority over ~/.airlock.toml
                              and ${XDG_CONFIG_HOME}/airlock/airlock.toml
      --read-only             Disable window management.
                              Useful if you want to use only debug-windows or other query commands.
    """

nonisolated(unsafe) private var _serverArgs = ServerArgs()
var serverArgs: ServerArgs { _serverArgs }
private func initServerArgs() {
    let args = CommandLine.arguments.slice(1...) ?? []
    if args.contains(where: { $0 == "-h" || $0 == "--help" }) {
        exit(0, out: serverHelp)
    }
    var index = 0
    while index < args.count {
        let current = args[index]
        index += 1
        switch current {
            case "--version", "-v":
                exit(0, out: "\(airlockAppVersion) \(gitHash)")
            case "--config-path":
                if let arg = args.getOrNil(atIndex: index) {
                    _serverArgs.configLocation = arg
                } else {
                    exit(1, err: "Missing <path> in --config-path flag")
                }
                index += 1
            case "--read-only":
                _serverArgs.isReadOnly = true
            case "-NSDocumentRevisionsDebugMode" where isDebug:
                // Skip Xcode CLI args.
                // Usually it's '-NSDocumentRevisionsDebugMode NO'/'-NSDocumentRevisionsDebugMode YES'
                while args.getOrNil(atIndex: index)?.starts(with: "-") == false { index += 1 }
            default:
                exit(1, err: "Unrecognized flag '\(current)'")
        }
    }
    if let path = serverArgs.configLocation, !FileManager.default.fileExists(atPath: path) {
        exit(1, err: "\(path) doesn't exist")
    }
}
