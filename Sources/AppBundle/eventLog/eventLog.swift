import AppKit
import Common
import Foundation

/// The running event log, or nil before startup and in tests that don't install one
@MainActor private(set) var eventLog: EventLogWriter?

@MainActor private var eventLogHealthTimer: Timer?

/// Release and debug builds write separate files, so a debug session never overwrites the release record
var eventLogFileName: String { airlockAppId == stableAirlockAppId ? "events.jsonl" : "events-debug.jsonl" }

let eventLogDirectory = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Logs/Airlock").path

/// Starts the log before any event producer is installed, so `started` is the first line of the run
@MainActor func startEventLog() {
    guard !isUnitTest, eventLog == nil else { return }
    let writer = EventLogWriter(settings: .init(directory: eventLogDirectory, fileName: eventLogFileName, pid: myPid))
    eventLog = writer
    writer.record(LifecycleRecord.started(
        version: airlockAppVersion,
        gitHash: gitHash,
        buildFlavor: isDebug ? "debug" : "release",
    ))
    writer.startTicking()
    // Menu Quit, logout, and updates. `deploy.sh` uses SIGTERM instead, see `restoreNativeAppSwitcherKeysOnExit`
    NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated { shutdownEventLog() }
    }
    // Health is read on the main actor, not on the worker, so a write stuck in the kernel still shows
    let timer = Timer(timeInterval: 10, repeats: true) { _ in
        MainActor.assumeIsolated { refreshEventLogWarning() }
    }
    // Common modes keep it running while the menu is open
    RunLoop.main.add(timer, forMode: .common)
    eventLogHealthTimer = timer
}

/// Writes `stopping` and waits up to a second for the worker. Safe to call more than once.
@MainActor func shutdownEventLog() {
    eventLog?.shutdown()
}

@MainActor func logEvent(_ payload: some Encodable & Sendable) {
    eventLog?.record(payload)
}

@MainActor func installEventLogForTests(_ writer: EventLogWriter?) {
    eventLog = writer
}

@MainActor func refreshEventLogWarning() {
    let warning = eventLog.flatMap { eventLogWarning($0.health, path: $0.settings.activePath) }
    if TrayMenuModel.shared.eventLogWarning != warning {
        TrayMenuModel.shared.eventLogWarning = warning
    }
}

/// The text of the menu item that says the log isn't being written, or nil when it is
func eventLogWarning(_ health: EventLogWriter.Health, path: String) -> String? {
    guard health.needsWarning else { return nil }
    let last = health.lastSuccess.map { formatTimestamp($0) } ?? "never"
    return "Event log not writing. Last write: \(last). \(path)"
}
