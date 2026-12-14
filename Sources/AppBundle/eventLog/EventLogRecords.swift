import Common
import Foundation

/// One line of the event log, captured where the event happened. The worker encodes it later, off the
/// main actor, so the payload holds only values copied at capture time.
struct EventLogRecord: Sendable {
    let date: Date
    let payload: any Encodable & Sendable
}

/// `prevent-focus-stealing` refused a window that macOS made key. Records Airlock's decision: which
/// window asked, which window held focus, and where Airlock asked macOS to put focus instead. It does
/// not show that macOS obeyed. Another block for the same window means macOS made it key again.
struct FocusBlockedRecord: Encodable, Sendable {
    // periphery:ignore - serialized to JSON
    private(set) var _event = "focus-blocked"
    // periphery:ignore - serialized to JSON
    let mode: String
    // periphery:ignore - serialized to JSON
    let trigger: String?
    // periphery:ignore - serialized to JSON
    let rejectedWindowId: UInt32
    // periphery:ignore - serialized to JSON
    let rejectedAppBundleId: String?
    // periphery:ignore - serialized to JSON
    let rejectedWorkspace: String?
    // periphery:ignore - serialized to JSON
    let previousWindowId: UInt32?
    // periphery:ignore - serialized to JSON
    let previousAppBundleId: String?
    // periphery:ignore - serialized to JSON
    let previousWorkspace: String
    /// `same-app-window`, `window`, `recent-shown-window`, `airlock`, or `none`: the branch `updateFocusCache` took
    // periphery:ignore - serialized to JSON
    let restoreAction: String
    // periphery:ignore - serialized to JSON
    let restoreTargetWindowId: UInt32?
    // periphery:ignore - serialized to JSON
    let restoreTargetAppBundleId: String?
}

/// macOS activated an app. Only the user-initiated grace window admits a focus change, so an
/// activation with no `grace-opened` shortly before it is what `prevent-focus-stealing` blocks.
struct AppActivatedRecord: Encodable, Sendable {
    // periphery:ignore - serialized to JSON
    private(set) var _event = "app-activated"
    // periphery:ignore - serialized to JSON
    let appBundleId: String?
    // periphery:ignore - serialized to JSON
    let pid: Int32
}

/// A running app didn't answer when Airlock asked for its window events, which a launching, hung, or suspended app
/// does. Airlock doesn't manage its windows until `app-answered` follows.
struct AppUnansweredRecord: Encodable, Sendable {
    // periphery:ignore - serialized to JSON
    private(set) var _event = "app-unanswered"
    // periphery:ignore - serialized to JSON
    let appBundleId: String?
    // periphery:ignore - serialized to JSON
    let pid: Int32
}

/// An app that had not answered did, on a later attempt. Airlock manages its windows from here on
struct AppAnsweredRecord: Encodable, Sendable {
    // periphery:ignore - serialized to JSON
    private(set) var _event = "app-answered"
    // periphery:ignore - serialized to JSON
    let appBundleId: String?
    // periphery:ignore - serialized to JSON
    let pid: Int32
}

/// What opened the one-second window in which focus changes count as the user's
enum GraceSource: String, Encodable, Sendable {
    case mouseDown = "mouse-down"
    case mouseUp = "mouse-up"
    case hotkey
    case cli
    case spaceChange = "space-change"
    case enable
    /// Airlock handed a link to the browser, which activates because the user clicked the link
    case link
}

struct GraceOpenedRecord: Encodable, Sendable {
    // periphery:ignore - serialized to JSON
    private(set) var _event = "grace-opened"
    // periphery:ignore - serialized to JSON
    let source: GraceSource
}

/// The user pressed Return or keypad Enter, which opens the one-second window in which an activated
/// app's window is pulled to the focused workspace. The recipient helps diagnose Raycast launches.
struct LaunchKeyPressedRecord: Encodable, Sendable {
    // periphery:ignore - serialized to JSON
    private(set) var _event = "launch-key-pressed"
    // periphery:ignore - serialized to JSON
    var sourceAppBundleId: String? = nil
    // periphery:ignore - serialized to JSON
    var capture: String? = nil
}

/// An app was activated right after a launch key press. Focus protection or Raycast launch
/// handling moved the window to the focused workspace and focused it instead.
struct WindowPulledRecord: Encodable, Sendable {
    // periphery:ignore - serialized to JSON
    private(set) var _event = "window-pulled"
    // periphery:ignore - serialized to JSON
    let mode: String
    // periphery:ignore - serialized to JSON
    let windowId: UInt32
    // periphery:ignore - serialized to JSON
    let appBundleId: String?
    /// Equal to `toWorkspace` when `always` blocked a window that was already here
    // periphery:ignore - serialized to JSON
    let fromWorkspace: String?
    // periphery:ignore - serialized to JSON
    let toWorkspace: String
}

/// Airlock is the default web browser and passed a link on. The link itself is never logged.
struct LinkOpenedRecord: Encodable, Sendable {
    // periphery:ignore - serialized to JSON
    private(set) var _event = "link-opened"
    /// `tab` (in the browser's window `windowId` on this workspace), `new-window`, or `forward`
    /// (the browser chose the window)
    // periphery:ignore - serialized to JSON
    let action: String
    // periphery:ignore - serialized to JSON
    let browserBundleId: String
    // periphery:ignore - serialized to JSON
    let workspace: String
    // periphery:ignore - serialized to JSON
    let windowId: UInt32?
}

/// `started`, `stopping`, `paused`, or `resumed`. Every line carries `airlockPid`, which pairs a
/// `stopping` with its run when a reinstall overlaps the old and new process.
struct LifecycleRecord: Encodable, Sendable {
    // periphery:ignore - serialized to JSON
    let _event: String
    // periphery:ignore - serialized to JSON
    let version: String?
    // periphery:ignore - serialized to JSON
    let gitHash: String?
    // periphery:ignore - serialized to JSON
    let buildFlavor: String?

    static func started(version: String, gitHash: String, buildFlavor: String) -> LifecycleRecord {
        LifecycleRecord(_event: "started", version: version, gitHash: gitHash, buildFlavor: buildFlavor)
    }
    static let stopping = LifecycleRecord(_event: "stopping", version: nil, gitHash: nil, buildFlavor: nil)
    static let paused = LifecycleRecord(_event: "paused", version: nil, gitHash: nil, buildFlavor: nil)
    static let resumed = LifecycleRecord(_event: "resumed", version: nil, gitHash: nil, buildFlavor: nil)
}

/// Written after an awake minute with no successful write, so the newest line says how recently the
/// writer was known to work
struct HeartbeatRecord: Encodable, Sendable {
    // periphery:ignore - serialized to JSON
    private(set) var _event = "heartbeat"
}

/// Records that were dropped or whose write was not confirmed. Always the first line of the next
/// successful write, so every record accepted after the loss comes after this line.
struct CaptureGapRecord: Encodable, Sendable {
    // periphery:ignore - serialized to JSON
    private(set) var _event = "capture-gap"
    // periphery:ignore - serialized to JSON
    let count: Int
    // periphery:ignore - serialized to JSON
    let firstTs: String
    // periphery:ignore - serialized to JSON
    let lastTs: String
}

/// A count of lost records and the times of the first and last of them
struct EventLogLoss: Equatable, Sendable {
    private(set) var count = 0
    private(set) var first: Date? = nil
    private(set) var last: Date? = nil

    var isEmpty: Bool { count == 0 }

    mutating func add(_ date: Date) {
        count += 1
        first = min(first ?? date, date)
        last = max(last ?? date, date)
    }

    mutating func merge(_ other: EventLogLoss) {
        guard let otherFirst = other.first, let otherLast = other.last else { return }
        count += other.count
        first = min(first ?? otherFirst, otherFirst)
        last = max(last ?? otherLast, otherLast)
    }
}
