@testable import AppBundle
import Common
import Foundation
import XCTest

/// A clock the tests move by hand. `monotonic` stands for awake time, `wall` for the date.
final class EventLogTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var _monotonic = Duration.seconds(1000)
    private var _wall = Date(timeIntervalSince1970: 1_800_000_000)
    private var _wallStep: TimeInterval = 0.001

    var monotonic: Duration { lock.withLock { _monotonic } }
    /// Each read advances the date by a millisecond, so records get distinct, ordered timestamps
    var wall: Date {
        lock.withLock {
            _wall += _wallStep
            return _wall
        }
    }

    func advance(_ duration: Duration) {
        lock.withLock {
            _monotonic += duration
            _wall += Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        }
    }

    /// Moves only the date, as sleep does
    func advanceWallOnly(_ seconds: TimeInterval) {
        lock.withLock { _wall += seconds }
    }
}

/// File operations that can fail or stall on demand
final class FaultyEventLogIo: EventLogFileIo, @unchecked Sendable {
    private let lock = NSLock()
    private var _failOpen = false
    private var _failWrites = false
    private var _failRename = false
    private var _failUnlink = false
    private var _shortWriteThenFail: Int? = nil
    private var _hold: DispatchSemaphore? = nil
    private var _openAttempts = 0

    var failOpen: Bool { get { lock.withLock { _failOpen } } set { lock.withLock { _failOpen = newValue } } }
    var failWrites: Bool { get { lock.withLock { _failWrites } } set { lock.withLock { _failWrites = newValue } } }
    var failRename: Bool { get { lock.withLock { _failRename } } set { lock.withLock { _failRename = newValue } } }
    var failUnlink: Bool { get { lock.withLock { _failUnlink } } set { lock.withLock { _failUnlink = newValue } } }
    /// The next write stores only this many bytes, and the write after it fails
    var shortWriteThenFail: Int? { get { lock.withLock { _shortWriteThenFail } } set { lock.withLock { _shortWriteThenFail = newValue } } }
    var openAttempts: Int { lock.withLock { _openAttempts } }

    /// Makes every write wait until `release()`
    func hold() { lock.withLock { _hold = DispatchSemaphore(value: 0) } }
    func release() {
        let hold = lock.withLock { () -> DispatchSemaphore? in
            defer { _hold = nil }
            return _hold
        }
        // Wake every waiter. A waiter that comes later sees no hold
        for _ in 0 ..< 100 { hold?.signal() }
    }

    override func openForAppend(_ path: String) throws -> Int32 {
        lock.withLock { _openAttempts += 1 }
        if failOpen { throw posixError(EACCES) }
        return try super.openForAppend(path)
    }

    /// Signaled each time a write starts waiting on `hold()`
    let enteredHeldWrite = DispatchSemaphore(value: 0)

    override func write(_ fd: Int32, _ bytes: UnsafeRawPointer, _ count: Int) -> Int {
        if let hold = lock.withLock({ _hold }) {
            enteredHeldWrite.signal()
            hold.wait()
        }
        if failWrites {
            errno = EIO
            return -1
        }
        if let limit = shortWriteThenFail {
            if limit < 0 {
                shortWriteThenFail = nil
                errno = EIO
                return -1
            }
            shortWriteThenFail = -1
            return super.write(fd, bytes, min(limit, count))
        }
        return super.write(fd, bytes, count)
    }

    override func rename(_ from: String, _ to: String) throws {
        if failRename { throw posixError(EACCES) }
        try super.rename(from, to)
    }

    override func unlink(_ path: String) throws {
        if failUnlink { throw posixError(EACCES) }
        try super.unlink(path)
    }
}

/// Counts reported errors
final class ErrorCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0
    var count: Int { lock.withLock { _count } }
    func report(_: any Error) { lock.withLock { _count += 1 } }
}

struct EventLogFixture {
    let directory: String
    let clock = EventLogTestClock()
    let io = FaultyEventLogIo()
    let errors = ErrorCounter()

    init() {
        directory = NSTemporaryDirectory() + "airlock-event-log-\(UUID().uuidString)"
    }

    func makeWriter(_ adjust: (inout EventLogWriter.Settings) -> Void = { _ in }) -> EventLogWriter {
        var settings = EventLogWriter.Settings(directory: directory, fileName: "events.jsonl", pid: 4242)
        settings.schedulesWork = false
        adjust(&settings)
        let clock = clock
        let errors = errors
        return EventLogWriter(
            settings: settings,
            io: io,
            monotonicNow: { clock.monotonic },
            wallNow: { clock.wall },
            reportError: { errors.report($0) },
        )
    }

    var activePath: String { directory + "/events.jsonl" }

    /// Archives in ascending order, then the active file
    var generations: [String] {
        let prefix = "events.jsonl."
        let numbers = ((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [])
            .compactMap { $0.hasPrefix(prefix) ? Int($0.dropFirst(prefix.count)) : nil }
            .sorted()
        return numbers.map { "\(activePath).\($0)" } + [activePath]
    }

    func rawLines(_ path: String) -> [String] {
        guard let data = FileManager.default.contents(atPath: path) else { return [] }
        return String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }

    /// Every parseable line of every generation, in read order
    var records: [[String: Any]] {
        generations.flatMap { rawLines($0) }.compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
        }
    }

    func records(_ event: String) -> [[String: Any]] {
        records.filter { $0["_event"] as? String == event }
    }

    func remove() {
        try? FileManager.default.removeItem(atPath: directory)
    }
}

/// A payload whose id makes it easy to tell which records survived
struct NumberedRecord: Encodable, Sendable {
    private(set) var _event = "numbered"
    // periphery:ignore - serialized to JSON
    let id: Int
    // periphery:ignore - serialized to JSON
    var padding: String = ""
}
