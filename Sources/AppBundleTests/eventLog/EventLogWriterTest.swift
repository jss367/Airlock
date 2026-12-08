@testable import AppBundle
import Common
import Foundation
import XCTest

/// The writer's file handling, bounds, loss reporting, and health, against a temporary directory
final class EventLogWriterTest: XCTestCase {
    private var fixture: EventLogFixture!

    override func setUp() {
        fixture = EventLogFixture()
    }

    override func tearDown() {
        fixture.io.release()
        fixture.remove()
    }

    private func ids() -> [Int] { fixture.records("numbered").compactMap { $0["id"] as? Int } }

    private func gapCount() -> Int { fixture.records("capture-gap").compactMap { $0["count"] as? Int }.reduce(0, +) }

    // MARK: Lines

    func testLineHasTimestampPidAndPayload() throws {
        let writer = fixture.makeWriter()
        writer.record(NumberedRecord(id: 7))
        writer.drain()
        let line = try XCTUnwrap(fixture.rawLines(fixture.activePath).singleOrNil())
        XCTAssertTrue(line.hasPrefix("{\"airlockPid\":4242,\"ts\":\""), line)
        let record = try XCTUnwrap(fixture.records.singleOrNil())
        XCTAssertEqual(record["_event"] as? String, "numbered")
        XCTAssertEqual(record["id"] as? Int, 7)
        // Local time with milliseconds and a UTC offset
        let ts = try XCTUnwrap(record["ts"] as? String)
        XCTAssertNotNil(ts.range(of: #"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}(Z|[+-]\d\d:\d\d)$"#, options: .regularExpression), ts)
    }

    func testOversizedLineIsCountedAsALoss() {
        let writer = fixture.makeWriter()
        writer.record(NumberedRecord(id: 1, padding: String(repeating: "x", count: 9000)))
        writer.record(NumberedRecord(id: 2))
        writer.drain()
        XCTAssertEqual(ids(), [2])
        XCTAssertEqual(gapCount(), 1)
        XCTAssertEqual(fixture.records.first?["_event"] as? String, "capture-gap")
    }

    // MARK: Rotation and file state

    func testRotationKeepsTheNewestLinesWithinTheCaps() throws {
        let lineLength = try encodedLength(NumberedRecord(id: 10, padding: String(repeating: "x", count: 100)))
        let cap = lineLength * 3
        let writer = fixture.makeWriter { $0.fileCap = cap }
        // Seven rotations and then some, one record per batch
        for id in 10 ..< 40 {
            writer.record(NumberedRecord(id: id, padding: String(repeating: "x", count: 100)))
            writer.drain()
        }
        let generations = fixture.generations
        XCTAssertLessThanOrEqual(generations.count, 6)
        for path in generations {
            let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path)[.size] as? Int)
            XCTAssertLessThanOrEqual(size, cap, path)
        }
        // Every retained line parses, and the ids are the newest ones, in order, with no holes
        let retained = generations.flatMap { fixture.rawLines($0) }
        XCTAssertEqual(retained.count, fixture.records.count)
        let ids = ids()
        XCTAssertEqual(ids, Array((40 - ids.count) ..< 40))
        XCTAssertEqual(ids.count, 6 * 3)
    }

    func testALineThatWouldCrossTheCapByOneByteStartsANewFile() throws {
        let lineLength = try encodedLength(NumberedRecord(id: 1))
        let writer = fixture.makeWriter { $0.fileCap = lineLength * 3 }
        for id in 1 ... 3 { writer.record(NumberedRecord(id: id)) }
        writer.drain()
        XCTAssertEqual(fixture.generations, [fixture.activePath], "three lines fit the cap exactly")
        writer.record(NumberedRecord(id: 4))
        writer.drain()
        XCTAssertEqual(fixture.rawLines(fixture.activePath + ".1").count, 3)
        XCTAssertEqual(fixture.rawLines(fixture.activePath).count, 1)
        XCTAssertEqual(ids(), [1, 2, 3, 4])
    }

    func testDeletedActiveFileIsRecreated() {
        let writer = fixture.makeWriter()
        writer.record(NumberedRecord(id: 1))
        writer.drain()
        try? FileManager.default.removeItem(atPath: fixture.activePath)
        writer.record(NumberedRecord(id: 2))
        writer.drain()
        XCTAssertEqual(ids(), [2])
    }

    func testTornLastLineIsLeftInPlaceAndSeparated() throws {
        let seed = "{\"_event\":\"numbered\",\"id\":1}\n{\"_event\":\"numb"
        try writeSeed(seed, to: fixture.activePath)
        let writer = fixture.makeWriter()
        writer.record(NumberedRecord(id: 2))
        writer.drain()
        let contents = try String(contentsOfFile: fixture.activePath, encoding: .utf8)
        XCTAssertTrue(contents.hasPrefix(seed + "\n"), "existing bytes are unchanged and the fragment ends its own line")
        XCTAssertEqual(ids(), [1, 2])
    }

    func testTornFileExactlyAtTheCapIsArchivedUnchanged() throws {
        let seed = "{\"_event\":\"numbered\",\"id\":1}\n" + String(repeating: "x", count: 40)
        try writeSeed(seed, to: fixture.activePath)
        let writer = fixture.makeWriter { $0.fileCap = seed.utf8.count }
        writer.record(NumberedRecord(id: 2))
        writer.drain()
        XCTAssertEqual(try String(contentsOfFile: fixture.activePath + ".1", encoding: .utf8), seed)
        let first = try XCTUnwrap(fixture.rawLines(fixture.activePath).first)
        XCTAssertNotNil(try? JSONSerialization.jsonObject(with: Data(first.utf8)), "the new file starts with a parseable line")
    }

    func testFailedRenameDoesNotAgeOutMoreArchives() throws {
        let cap = 200
        try seedFiveArchivesAndAFullActiveFile(cap: cap)
        fixture.io.failRename = true
        var writer = fixture.makeWriter { $0.fileCap = cap }
        writer.record(NumberedRecord(id: 100))
        writer.drain()
        // The first attempt deleted the oldest archive and then failed. Snapshot what is left
        let survivors = (2 ... 5).map { fixture.activePath + ".\($0)" } + [fixture.activePath]
        let before = try survivors.map { try Data(contentsOf: URL(fileURLWithPath: $0)) }
        for attempt in 0 ..< 3 {
            if attempt == 2 { writer = fixture.makeWriter { $0.fileCap = cap } } // a restart
            fixture.clock.advance(.seconds(61))
            writer.record(NumberedRecord(id: 101 + attempt))
            writer.tick()
        }
        let after = try survivors.map { try Data(contentsOf: URL(fileURLWithPath: $0)) }
        XCTAssertEqual(before, after)
    }

    func testFailedUnlinkStopsRotationAndTheGapCountsEverything() throws {
        let cap = 200
        try seedFiveArchivesAndAFullActiveFile(cap: cap)
        let activeBefore = try Data(contentsOf: URL(fileURLWithPath: fixture.activePath))
        fixture.io.failUnlink = true
        let writer = fixture.makeWriter { $0.fileCap = cap }
        var submitted = 0
        for _ in 0 ..< 4 {
            writer.record(NumberedRecord(id: 200 + submitted))
            submitted += 1
            fixture.clock.advance(.seconds(61))
            writer.tick()
        }
        XCTAssertEqual(fixture.generations.count, 6, "no sixth archive")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: fixture.activePath)), activeBefore, "the active file doesn't grow")
        fixture.io.failUnlink = false
        fixture.clock.advance(.seconds(61))
        writer.tick()
        XCTAssertEqual(fixture.generations.count, 6)
        XCTAssertEqual(gapCount(), submitted)
    }

    func testShortWriteCountsTheWholeBatch() throws {
        let lines = try (1 ... 3).map { try encodedLength(NumberedRecord(id: $0)) }
        fixture.io.shortWriteThenFail = lines[0] + lines[1] / 2
        let writer = fixture.makeWriter()
        for id in 1 ... 3 { writer.record(NumberedRecord(id: id)) }
        writer.drain()
        XCTAssertTrue(writer.health.isFailing)
        fixture.clock.advance(.seconds(61))
        writer.record(NumberedRecord(id: 4))
        writer.tick()
        XCTAssertEqual(ids(), [1, 4], "the first line survives once")
        let gap = try XCTUnwrap(fixture.records("capture-gap").singleOrNil())
        XCTAssertEqual(gap["count"] as? Int, 3)
        // The range covers all three records: they were stamped before the next one
        let rawLines = fixture.rawLines(fixture.activePath)
        XCTAssertTrue(rawLines.contains { $0.contains("\"capture-gap\"") })
        XCTAssertNotNil(try? JSONSerialization.jsonObject(with: Data(rawLines.last!.utf8)), "the next event parses on its own line")
    }

    // MARK: Bounds, health, and loss

    func testStalledWriterDropsBeyondTheCapAndReportsTheExactLoss() throws {
        let writer = fixture.makeWriter()
        fixture.io.hold()
        writer.record(NumberedRecord(id: 0))
        writer.drainOnWorker()
        fixture.io.enteredHeldWrite.wait()

        var dates: [Int: Date] = [:]
        let start = Date()
        for id in 1 ... 1000 {
            writer.record(NumberedRecord(id: id))
            dates[id] = Date()
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5, "the producer never waits on the worker")

        fixture.clock.advance(.seconds(150))
        XCTAssertTrue(writer.health.needsWarning, "a stuck write shows without the worker's help")

        fixture.io.release()
        writer.waitUntilIdle()
        writer.record(NumberedRecord(id: 5000))
        writer.drain()

        let written = Set(ids())
        let missing = (0 ... 1000).filter { !written.contains($0) }
        XCTAssertEqual(written.count - 1, 256, "256 outstanding: the held record plus 255 queued, plus the late one")
        let gap = try XCTUnwrap(fixture.records("capture-gap").singleOrNil())
        XCTAssertEqual(gap["count"] as? Int, missing.count)
        // The gap line comes before the event submitted after the loss
        let events = fixture.records.map { $0["_event"] as? String }
        let gapIndex = try XCTUnwrap(events.firstIndex(of: "capture-gap"))
        let lateIndex = try XCTUnwrap(fixture.records.firstIndex { $0["id"] as? Int == 5000 })
        XCTAssertLessThan(gapIndex, lateIndex)
        XCTAssertFalse(writer.health.needsWarning)
    }

    func testLossRangeMatchesTheMissingRecords() throws {
        let writer = fixture.makeWriter { $0.maxOutstanding = 3 }
        for id in 1 ... 6 { writer.record(NumberedRecord(id: id)) }
        writer.drain()
        let gap = try XCTUnwrap(fixture.records("capture-gap").singleOrNil())
        XCTAssertEqual(gap["count"] as? Int, 3)
        XCTAssertEqual(ids(), [1, 2, 3])
        // Records 4 to 6 were stamped after the last written one
        let lastWritten = try XCTUnwrap(fixture.records("numbered").last?["ts"] as? String)
        let first = try XCTUnwrap(gap["firstTs"] as? String)
        let last = try XCTUnwrap(gap["lastTs"] as? String)
        XCTAssertLessThan(lastWritten, first)
        XCTAssertLessThan(first, last)
    }

    func testSleepIsNotStaleTime() {
        let writer = fixture.makeWriter()
        writer.record(NumberedRecord(id: 1))
        writer.drain()
        fixture.clock.advanceWallOnly(8 * 3600)
        XCTAssertFalse(writer.health.needsWarning)
    }

    func testIdleWriterWritesAHeartbeatEachMinute() {
        let writer = fixture.makeWriter()
        var timestamps: [String] = []
        for _ in 0 ..< 3 {
            fixture.clock.advance(.seconds(60))
            writer.tick()
            timestamps.append(fixture.records.last?["ts"] as? String ?? "")
        }
        XCTAssertEqual(fixture.records("heartbeat").count, 3)
        XCTAssertEqual(timestamps, timestamps.sorted())
        XCTAssertEqual(Set(timestamps).count, 3)
        XCTAssertFalse(writer.health.needsWarning)
    }

    func testNoHeartbeatBeforeAMinute() {
        let writer = fixture.makeWriter()
        fixture.clock.advance(.seconds(50))
        writer.tick()
        XCTAssertEqual(fixture.records.count, 0)
    }

    func testPersistentAppendErrorsBackOffAndRecover() {
        assertBacksOffAndRecovers(cap: 10_000_000) { self.fixture.io.failWrites = $0 }
    }

    func testPersistentRotationErrorsBackOffAndRecover() throws {
        try seedFiveArchivesAndAFullActiveFile(cap: 200)
        assertBacksOffAndRecovers(cap: 200) { self.fixture.io.failRename = $0 }
    }

    // MARK: Shutdown

    func testShutdownWritesEverythingAcceptedThenStopping() {
        let writer = fixture.makeWriter { $0.maxOutstanding = 4 }
        fixture.io.hold()
        writer.record(NumberedRecord(id: 0))
        writer.drainOnWorker()
        fixture.io.enteredHeldWrite.wait()
        for id in 1 ... 4 { writer.record(NumberedRecord(id: id)) } // 1 to 3 fit, 4 is dropped
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { self.fixture.io.release() }
        writer.shutdown(timeout: .seconds(5))
        XCTAssertEqual(ids(), [0, 1, 2, 3])
        XCTAssertEqual(gapCount(), 1)
        XCTAssertEqual(fixture.records.last?["_event"] as? String, "stopping")
        XCTAssertEqual(fixture.records("stopping").count, 1)
    }

    func testShutdownGivesUpOnAStuckWorker() {
        let writer = fixture.makeWriter()
        fixture.io.hold()
        writer.record(NumberedRecord(id: 0))
        writer.drainOnWorker()
        fixture.io.enteredHeldWrite.wait()
        let start = Date()
        writer.shutdown(timeout: .milliseconds(300))
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5)
        fixture.io.release()
        writer.waitUntilIdle()
        XCTAssertEqual(fixture.records("stopping").count, 0, "a run that wasn't flushed has no clean stop")
    }

    func testShutdownClosesAdmission() {
        let writer = fixture.makeWriter()
        writer.shutdown()
        writer.record(NumberedRecord(id: 1))
        writer.drain()
        XCTAssertEqual(fixture.records.map { $0["_event"] as? String }, ["stopping"])
    }

    // MARK: Helpers

    private func assertBacksOffAndRecovers(cap: Int, file: StaticString = #filePath, line: UInt = #line, setFailing: (Bool) -> Void) {
        let writer = fixture.makeWriter { $0.fileCap = cap }
        setFailing(true)
        writer.record(NumberedRecord(id: 1))
        writer.drain()
        let opensAfterFirstFailure = fixture.io.openAttempts
        // Five minutes of events, ticking every ten seconds
        for step in 0 ..< 30 {
            writer.record(NumberedRecord(id: 2 + step))
            fixture.clock.advance(.seconds(10))
            writer.tick()
        }
        XCTAssertLessThanOrEqual(fixture.io.openAttempts - opensAfterFirstFailure, 5, file: file, line: line)
        XCTAssertEqual(fixture.errors.count, 1, file: file, line: line)
        XCTAssertTrue(writer.health.needsWarning, file: file, line: line)
        for path in fixture.generations {
            let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
            XCTAssertLessThanOrEqual(size, cap, file: file, line: line)
        }
        setFailing(false)
        fixture.clock.advance(.seconds(60))
        writer.tick()
        XCTAssertGreaterThan(gapCount(), 0, file: file, line: line)
        XCTAssertFalse(writer.health.needsWarning, file: file, line: line)
    }

    private func encodedLength(_ record: NumberedRecord) throws -> Int {
        let probe = EventLogFixture()
        defer { probe.remove() }
        let writer = probe.makeWriter()
        writer.record(record)
        writer.drain()
        return try XCTUnwrap(FileManager.default.attributesOfItem(atPath: probe.activePath)[.size] as? Int)
    }

    private func writeSeed(_ contents: String, to path: String) throws {
        try FileManager.default.createDirectory(atPath: fixture.directory, withIntermediateDirectories: true)
        try contents.write(toFile: path, atomically: false, encoding: .utf8)
    }

    private func seedFiveArchivesAndAFullActiveFile(cap: Int) throws {
        for number in 1 ... 5 {
            try writeSeed("{\"_event\":\"numbered\",\"id\":\(number)}\n", to: fixture.activePath + ".\(number)")
        }
        try writeSeed(String(repeating: "{\"_event\":\"filler\"}\n", count: cap / 20), to: fixture.activePath)
    }
}
