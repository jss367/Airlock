import AppKit
import Darwin
import Foundation

public let socketPath = "/tmp/\(airlockAppId)-\(unixUserName).sock"
public let unixUserName = NSUserName()
public let mainModeId = "main"

@TaskLocal
public var refreshSessionEvent: RefreshSessionEvent? = nil

@TaskLocal
private var recursionDetectorDuringTermination = false

public func dieT<T>(
    _ __message: String = "",
    file: StaticString = #fileID,
    line: Int = #line,
    column: Int = #column,
    function: String = #function,
) -> T {
    let _message = __message.contains("\n") ? "\n" + __message.prefixLines(with: "    ") : __message
    let thread = Thread.current
    let message =
        """
        Please report to:
            https://github.com/jss367/Airlock/issues
            Please describe what you did to trigger this error

        Message: \(_message)
        Version: \(airlockAppVersion)
        Git hash: \(gitHash)
        refreshSessionEvent: \(refreshSessionEvent.prettyDescription)
        Date: \(Date.now)
        Thread name: \(thread.name.prettyDescription)
        Is main thread: \(thread.isMainThread)
        axTaskLocalAppThreadToken: \(axTaskLocalAppThreadToken.prettyDescription)
        macOS version: \(ProcessInfo().operatingSystemVersionString)
        Coordinate: \(file):\(line):\(column) \(function)
        recursionDetectorDuringTermination: \(recursionDetectorDuringTermination)
        cli: \(isCli)
        Monitor count: \(NSScreen.screens.count)
        Displays have separate spaces: \(NSScreen.screensHaveSeparateSpaces)

        Stacktrace:
        \(getStringStacktrace())
        """
    if !isUnitTest && isServer {
        showMessageInGui(
            filenameIfConsoleApp: recursionDetectorDuringTermination
                ? "airlock-runtime-error-recursion.txt"
                : "airlock-runtime-error.txt",
            title: "Airlock Runtime Error",
            message: message,
        )
    }
    if !recursionDetectorDuringTermination {
        $recursionDetectorDuringTermination.withValue(true) {
            _ = runTerminationHandlerBeforeDying(terminationHandler, timeout: terminationHandlerTimeout)
        }
    }
    fatalError("\n" + message)
}

/// How long `die` waits for the termination handler before crashing anyway. Restoring windows from screen corners
/// takes one AX read and one AX write per window, normally a few milliseconds each. The bound matters when an app
/// stops answering AX requests, each of which can then block for seconds: Airlock must still crash, so that it can be
/// restarted, instead of hanging with windows parked in corners.
public let terminationHandlerTimeout: DispatchTimeInterval = .seconds(5)

/// Runs `handler` before dying. Returns whether it finished before `timeout`, and never blocks longer than that.
func runTerminationHandlerBeforeDying(_ handler: any TerminationHandler, timeout: DispatchTimeInterval) -> Bool {
    let deadline = DispatchTime.now() + timeout
    if Thread.isMainThread {
        // The async variant can't run here. Main-actor work is scheduled on the main dispatch queue, and code on the
        // main thread is almost always itself a main-queue job (any main-actor Task), which holds the queue until it
        // returns. Spinning the run loop doesn't help: a nested run loop doesn't drain the main queue from inside a
        // main-queue job.
        return MainActor.assumeIsolated { handler.beforeTerminationBlocking(deadline: deadline) }
    }
    let semaphore = DispatchSemaphore(value: 0)
    Task {
        defer { semaphore.signal() }
        // The error is dropped on purpose. We are already dying, and fatalError follows.
        try? await handler.beforeTermination()
    }
    return semaphore.wait(timeout: deadline) == .success
}

public enum RefreshSessionEvent: Sendable, CustomStringConvertible {
    case configAutoReload
    case globalObserver(String)
    case globalObserverLeftMouseUp
    case menuBarButton
    case appSwitcher
    case quickSwitcher
    case appLauncher
    case linkOpened
    case appAnswered
    case missionControl
    case hotkeyBinding
    case startup
    case socketServer(any CmdArgs)
    case resetManipulatedWithMouse
    case ax(String)
    case onFocusedMonitorChanged
    case onFocusChanged
    case onModeChanged
    case onWindowDetected

    public var isStartup: Bool {
        if case .startup = self { return true } else { return false }
    }

    /// Whether the event is evidence that focus moved, and so whether the session it starts should
    /// sync focus from macOS.
    ///
    /// A window that moved or resized says nothing about which window has focus, and Airlock moves
    /// windows constantly: every workspace switch parks the outgoing workspace's windows in a
    /// corner. Adopting macOS's focused window during one of those moves reads whatever transient
    /// state the app is in mid-move, and an app with windows on two workspaces will report the
    /// window Airlock just parked. Following it switches workspaces, which parks the other
    /// workspace's windows, which fires another move: the two workspaces then flip back and forth
    /// until something else takes focus. Real focus changes arrive on their own notifications.
    public var mayHaveChangedFocus: Bool {
        if case .ax(let notif) = self {
            return notif != kAXMovedNotification as String && notif != kAXResizedNotification as String
        }
        return true
    }

    /// Compact identifier of what triggered the refresh session. Suitable for the event stream:
    /// unlike `description`, it never embeds command arguments, which can be arbitrarily long.
    public var trigger: String {
        switch self {
            case .ax(let notif): "ax(\(notif))"
            case .configAutoReload: "config-auto-reload"
            case .globalObserver(let notif): "global-observer(\(notif))"
            case .globalObserverLeftMouseUp: "global-observer-left-mouse-up"
            case .hotkeyBinding: "hotkey-binding"
            case .menuBarButton: "menu-bar-button"
            case .appSwitcher: "app-switcher"
            case .quickSwitcher: "quick-switcher"
            case .appLauncher: "app-launcher"
            case .linkOpened: "link-opened"
            case .appAnswered: "app-answered"
            case .missionControl: "mission-control"
            case .resetManipulatedWithMouse: "reset-manipulated-with-mouse"
            case .socketServer(let args): "socket-server(\(args.kind.rawValue))"
            case .startup: "startup"
            case .onFocusedMonitorChanged: "on-focused-monitor-changed"
            case .onFocusChanged: "on-focus-changed"
            case .onModeChanged: "on-mode-changed"
            case .onWindowDetected: "on-window-detected"
        }
    }

    public var description: String {
        switch self {
            case .ax(let str): "ax(\(str))"
            case .configAutoReload: "configAutoReload"
            case .globalObserver(let str): "globalObserver(\(str))"
            case .globalObserverLeftMouseUp: "globalObserverLeftMouseUp"
            case .hotkeyBinding: "hotkeyBinding"
            case .menuBarButton: "menuBarButton"
            case .appSwitcher: "appSwitcher"
            case .quickSwitcher: "quickSwitcher"
            case .appLauncher: "appLauncher"
            case .linkOpened: "linkOpened"
            case .appAnswered: "appAnswered"
            case .missionControl: "missionControl"
            case .resetManipulatedWithMouse: "resetManipulatedWithMouse"
            case .socketServer(let args): "socketServer: \(args)"
            case .startup: "startup"
            case .onFocusedMonitorChanged: "onFocusedMonitorChanged"
            case .onFocusChanged: "onFocusChanged"
            case .onModeChanged: "onModeChanged"
            case .onWindowDetected: "onWindowDetected"
        }
    }
}

public func throwT<T>(_ error: Error) throws -> T {
    throw error
}

public func getStringStacktrace() -> String { Thread.callStackSymbols.joined(separator: "\n") }

@inlinable public func die(
    _ message: String = "",
    file: StaticString = #fileID,
    line: Int = #line,
    column: Int = #column,
    function: String = #function,
) -> Never {
    dieT(message, file: file, line: line, column: column, function: function)
}

public func check(
    _ condition: Bool,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #fileID,
    line: Int = #line,
    column: Int = #column,
    function: String = #function,
) {
    if !condition {
        die(message(), file: file, line: line, column: column, function: function)
    }
}

public var isUnitTest: Bool { NSClassFromString("XCTestCase") != nil }

extension CaseIterable where Self: RawRepresentable, RawValue == String {
    public static var cliArgsCases: [String] { allCases.map(\.rawValue) }
    public static var unionLiteral: String { cliArgsCases.joinedCliArgs }
}

extension [String] {
    public var joinedCliArgs: String { "(" + self.joined(separator: "|") + ")" }
}

extension Int {
    public func toDouble() -> Double { Double(self) }
}

public func + <K, V>(lhs: [K: V], rhs: [K: V]) -> [K: V] {
    lhs.merging(rhs) { _, r in r }
}

extension String {
    public func removePrefix(_ prefix: String) -> String {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : self
    }

    public func prependLines(_ prefix: String) -> String {
        split(separator: "\n").map { prefix + $0 }.joined(separator: "\n")
    }
}

extension Bool {
    /// Implication
    /// | a     | b     | a.implies(b) |
    /// |-------|-------|--------------|
    /// | false | false | true         |
    /// | false | true  | true         |
    /// | true  | false | false        |
    /// | true  | true  | true         |
    public func implies(_ mustHold: @autoclosure () -> Bool) -> Bool { !self || mustHold() }
}

extension URL {
    public func open(with url: URL) {
        NSWorkspace.shared.open([self], withApplicationAt: url, configuration: NSWorkspace.OpenConfiguration())
    }
}

public func eprint(_ msg: String) {
    fputs(msg + "\n", stderr)
}

public func exit(_ exitCode: Int32, out: String? = nil, err: String? = nil) -> Never {
    exitT(exitCode, out: out, err: err)
}

public func exitT<T>(_ exitCode: Int32, out: String? = nil, err: String? = nil) -> T {
    if let out { print(out) }
    if let err { eprint(err) }
    exit(exitCode)
}

@inlinable
public func allowOnlyCancellationError<T>(_ block: () async throws -> sending T) async throws -> sending T {
    do {
        return try await block()
    } catch let e as CancellationError {
        throw e
    } catch {
        die("throws must only be used for CancellationError")
    }
}
