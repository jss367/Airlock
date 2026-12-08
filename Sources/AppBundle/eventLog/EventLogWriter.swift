import Common
import Foundation

/// Appends event records to a JSON-lines file from one background worker.
///
/// Producers only copy values into a bounded FIFO under a lock, so a slow or stuck disk never stalls
/// the main actor: a full FIFO drops the record and counts it. The worker writes a batch after one
/// second or 64 records, opening the file for each batch so a deleted or renamed file is recreated.
/// Every loss is reported by a `capture-gap` line, written first in the next successful batch.
final class EventLogWriter: @unchecked Sendable {
    struct Settings: Sendable {
        var directory: String
        var fileName: String
        var pid: Int32
        var fileCap = 10_000_000
        var archiveLimit = 5
        var maxOutstanding = 256
        var batchSize = 64
        var maxLineBytes = 8 * 1024
        var flushDelay = Duration.seconds(1)
        var heartbeatInterval = Duration.seconds(60)
        var retryInterval = Duration.seconds(60)
        var staleLimit = Duration.seconds(120)
        var tickInterval = Duration.seconds(10)
        /// Off in tests, which drain and tick by hand
        var schedulesWork = true

        var activePath: String { (directory as NSString).appendingPathComponent(fileName) }
        func archivePath(_ number: Int) -> String { activePath + ".\(number)" }
    }

    struct Health: Equatable, Sendable {
        /// The last write failed, and the writer is waiting to retry
        let isFailing: Bool
        /// No write has been confirmed for longer than `staleLimit` of awake time
        let isStale: Bool
        let lastSuccess: Date?

        var needsWarning: Bool { isFailing || isStale }
    }

    let settings: Settings
    private let io: EventLogFileIo
    /// Awake time. Must not advance during sleep, or every wake would look like a stalled writer
    private let monotonicNow: @Sendable () -> Duration
    private let wallNow: @Sendable () -> Date
    private let reportError: @Sendable (any Error) -> Void
    private let workQueue = DispatchQueue(label: "\(airlockAppId).event-log", qos: .utility)
    private var tickTimer: DispatchSourceTimer?

    private let lock = NSLock()
    // Everything below is guarded by `lock`
    private var pending: [EventLogRecord] = []
    private var inFlight = 0
    private var loss = EventLogLoss()
    private var isClosed = false
    private var isAbandoned = false
    private var delayedDrainScheduled = false
    private var immediateDrainScheduled = false
    private var isFailing = false
    private var outageReported = false
    private var nextRetry = Duration.zero
    private var lastSuccessMonotonic: Duration
    private var lastSuccessDate: Date?

    init(
        settings: Settings,
        io: EventLogFileIo = EventLogFileIo(),
        monotonicNow: @escaping @Sendable () -> Duration = suspendingUptime,
        wallNow: @escaping @Sendable () -> Date = { Date() },
        reportError: @escaping @Sendable (any Error) -> Void = { _ = logAppError($0, operation: "Writing the event log") },
    ) {
        self.settings = settings
        self.io = io
        self.monotonicNow = monotonicNow
        self.wallNow = wallNow
        self.reportError = reportError
        // Start the staleness clock at launch, so a writer that never succeeds warns after `staleLimit`
        self.lastSuccessMonotonic = monotonicNow()
    }

    // MARK: Producer side. Never blocks on the worker

    func record(_ payload: any Encodable & Sendable) {
        let date = wallNow()
        let (drainNow, drainLater) = lock.withLock { () -> (Bool, Bool) in
            guard !isClosed else { return (false, false) }
            guard pending.count + inFlight < settings.maxOutstanding else {
                loss.add(date)
                return (false, false)
            }
            pending.append(EventLogRecord(date: date, payload: payload))
            return claimDrainScheduling()
        }
        scheduleDrain(now: drainNow, later: drainLater)
    }

    var health: Health {
        lock.withLock {
            Health(
                isFailing: isFailing,
                isStale: monotonicNow() - lastSuccessMonotonic > settings.staleLimit,
                lastSuccess: lastSuccessDate,
            )
        }
    }

    // MARK: Lifecycle

    /// Starts the timer that writes heartbeats and retries after a failure. `DispatchTime` doesn't
    /// advance during sleep, so a sleeping Mac neither writes heartbeats nor counts as stale.
    func startTicking() {
        guard settings.schedulesWork, tickTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: workQueue)
        let interval = DispatchTimeInterval.milliseconds(Int(settings.tickInterval / .milliseconds(1)))
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .seconds(1))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        tickTimer = timer
    }

    /// Closes admission, writes everything accepted plus `stopping` as the last line, and waits for
    /// the worker up to `timeout`. Needs nothing from the main actor, so it can run from a signal
    /// handler on the main queue. A worker still stuck at the deadline writes nothing more, so a
    /// run that was not flushed has no clean `stopping` line.
    func shutdown(timeout: Duration = .seconds(1)) {
        let accepted = lock.withLock { () -> Bool in
            guard !isClosed else { return false }
            isClosed = true
            // The terminal marker bypasses the FIFO cap: it must follow every accepted record
            pending.append(EventLogRecord(date: wallNow(), payload: LifecycleRecord.stopping))
            return true
        }
        guard accepted else { return }
        tickTimer?.cancel()
        let done = DispatchSemaphore(value: 0)
        workQueue.async {
            self.drain(ignoringBackoff: true)
            done.signal()
        }
        let deadline = DispatchTime.now() + .milliseconds(Int(timeout / .milliseconds(1)))
        if done.wait(timeout: deadline) == .timedOut {
            lock.withLock { isAbandoned = true }
        }
    }

    // MARK: Worker side

    /// One timer tick: retry after a failure, report a pending loss, or write a heartbeat after an
    /// idle awake minute. Runs on the worker queue in production; tests call it directly.
    func tick() {
        enum Action { case none, drain, heartbeat }
        let action = lock.withLock { () -> Action in
            guard !isClosed, !isAbandoned else { return .none }
            let now = monotonicNow()
            if isFailing { return now >= nextRetry ? .drain : .none }
            if !loss.isEmpty || !pending.isEmpty { return .drain }
            let idle = inFlight == 0
            return idle && now - lastSuccessMonotonic >= settings.heartbeatInterval ? .heartbeat : .none
        }
        switch action {
            case .none: break
            case .drain: drain()
            case .heartbeat:
                record(HeartbeatRecord())
                drain()
        }
    }

    /// Writes everything pending as one batch. Runs on the worker queue in production; tests call it
    /// directly.
    func drain(ignoringBackoff: Bool = false) {
        let claimed = lock.withLock { () -> (batch: [EventLogRecord], report: EventLogLoss)? in
            delayedDrainScheduled = false
            immediateDrainScheduled = false
            guard !isAbandoned else { return nil }
            if isFailing && !ignoringBackoff && monotonicNow() < nextRetry { return nil }
            guard !pending.isEmpty || !loss.isEmpty else { return nil }
            let batch = pending
            pending = []
            inFlight = batch.count
            let report = loss
            loss = EventLogLoss()
            return (batch, report)
        }
        guard let (batch, report) = claimed else { return }

        var gap = report
        var lines: [Data] = []
        var writtenDates: [Date] = []
        for record in batch {
            if let line = try? encodeLine(record.payload, date: record.date), line.count <= settings.maxLineBytes {
                lines.append(line)
                writtenDates.append(record.date)
            } else {
                gap.add(record.date)
            }
        }
        if let first = gap.first, let last = gap.last,
           let gapLine = try? encodeLine(
               CaptureGapRecord(count: gap.count, firstTs: formatTimestamp(first), lastTs: formatTimestamp(last)),
               date: wallNow(),
           )
        {
            lines.insert(gapLine, at: 0)
        }

        let failure: (any Error)?
        if lock.withLock({ isAbandoned }) {
            failure = CancellationError()
        } else {
            do {
                try writeLines(lines)
                failure = nil
            } catch {
                failure = error
            }
        }

        let (shouldReport, drainNow, drainLater) = lock.withLock { () -> (Bool, Bool, Bool) in
            inFlight = 0
            if failure != nil {
                // Discard the batch, and count all of it: lines that reached the file before the error
                // stay there, so the count can overstate the loss, but the range covers all of it
                loss.merge(gap)
                for date in writtenDates { loss.add(date) }
                isFailing = true
                nextRetry = monotonicNow() + settings.retryInterval
                let shouldReport = !outageReported
                outageReported = true
                return (shouldReport, false, false)
            }
            isFailing = false
            outageReported = false
            lastSuccessMonotonic = monotonicNow()
            lastSuccessDate = wallNow()
            let (now, later) = pending.isEmpty ? (false, false) : claimDrainScheduling()
            return (false, now, later)
        }
        if shouldReport, let failure, !(failure is CancellationError) { reportError(failure) }
        scheduleDrain(now: drainNow, later: drainLater)
    }

    /// Blocks until the worker has finished what is queued. For tests.
    func waitUntilIdle() {
        workQueue.sync {}
    }

    /// Runs a drain on the worker queue, as production scheduling does. For tests.
    func drainOnWorker() {
        workQueue.async { self.drain() }
    }

    // MARK: Private

    /// Call with `lock` held. Returns which drains the caller must schedule after unlocking.
    private func claimDrainScheduling() -> (now: Bool, later: Bool) {
        guard settings.schedulesWork, !isFailing else { return (false, false) }
        if pending.count >= settings.batchSize && !immediateDrainScheduled {
            immediateDrainScheduled = true
            return (true, false)
        }
        if !delayedDrainScheduled && !immediateDrainScheduled {
            delayedDrainScheduled = true
            return (false, true)
        }
        return (false, false)
    }

    private func scheduleDrain(now: Bool, later: Bool) {
        if now {
            workQueue.async { self.drain() }
        } else if later {
            let delay = DispatchTimeInterval.milliseconds(Int(settings.flushDelay / .milliseconds(1)))
            workQueue.asyncAfter(deadline: .now() + delay) { self.drain() }
        }
    }

    private func encodeLine(_ payload: any Encodable, date: Date) throws -> Data {
        let body = try eventLogEncoder.encode(payload)
        var line = Data("{\"airlockPid\":\(settings.pid),\"ts\":\"\(formatTimestamp(date))\"".utf8)
        if body.count > 2 {
            line.append(UInt8(ascii: ","))
            line.append(body.dropFirst())
        } else {
            line.append(UInt8(ascii: "}"))
        }
        line.append(UInt8(ascii: "\n"))
        return line
    }

    /// Appends `lines` in order, rotating when the next line would take the active file past the cap.
    /// The lines going to one file are written as one buffer. Never rewrites bytes already on disk.
    private func writeLines(_ lines: [Data]) throws {
        guard !lines.isEmpty else { return }
        let path = settings.activePath
        var fd = try io.openForAppend(path)
        defer { if fd >= 0 { io.close(fd) } }
        var size = try io.size(fd)
        // A torn last line from a crash gets a newline in front of the next record, so both parse
        var needsSeparator = false
        if size > 0 { needsSeparator = try io.lastByte(path, size: size) != UInt8(ascii: "\n") }
        var buffer = Data()
        for line in lines {
            let needed = (needsSeparator ? 1 : 0) + line.count
            if size + buffer.count > 0 && size + buffer.count + needed > settings.fileCap {
                try writeAll(fd, &buffer)
                size = 0
                io.close(fd)
                fd = -1
                try rotate()
                fd = try io.openForAppend(path)
                needsSeparator = false
            }
            if needsSeparator {
                buffer.append(UInt8(ascii: "\n"))
                needsSeparator = false
            }
            buffer.append(line)
        }
        try writeAll(fd, &buffer)
    }

    private func writeAll(_ fd: Int32, _ buffer: inout Data) throws {
        var offset = 0
        while offset < buffer.count {
            let written = buffer.withUnsafeBytes { bytes in
                io.write(fd, bytes.baseAddress! + offset, bytes.count - offset)
            }
            guard written > 0 else { throw written < 0 ? posixError() : posixError(EIO) }
            offset += written
        }
        buffer.removeAll(keepingCapacity: true)
    }

    /// Renames the active file to one above the highest archive number, after deleting the lowest
    /// archives until `archiveLimit - 1` remain. A failed delete stops the rotation before the
    /// rename, so a directory that refuses deletes can't collect archives past the cap.
    private func rotate() throws {
        let prefix = settings.fileName + "."
        let numbers = io.directoryEntries(settings.directory)
            .compactMap { $0.hasPrefix(prefix) ? Int($0.dropFirst(prefix.count)) : nil }
            .sorted()
        var remaining = numbers[...]
        while remaining.count >= settings.archiveLimit {
            try io.unlink(settings.archivePath(remaining.removeFirst()))
        }
        try io.rename(settings.activePath, settings.archivePath((numbers.last ?? 0) + 1))
    }
}

private let eventLogEncoder: JSONEncoder = {
    let encoder = JSONEncoder()
    // The same options as the subscribe stream, so a log line and a wire event read the same
    encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
    return encoder
}()

/// Local time with milliseconds and the UTC offset, e.g. 2026-12-08T09:39:12.123-08:00
func formatTimestamp(_ date: Date) -> String {
    timestampFormatter.string(from: date)
}

// ISO8601DateFormatter is thread safe
nonisolated(unsafe) private let timestampFormatter: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    formatter.timeZone = .autoupdatingCurrent
    return formatter
}()

private let processStart = SuspendingClock().now

/// Time since launch, not counting sleep
@Sendable func suspendingUptime() -> Duration {
    SuspendingClock().now - processStart
}
