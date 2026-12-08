import Darwin
import Foundation

/// The file operations the event log writer uses. Tests subclass it to fail or stall an operation.
class EventLogFileIo: @unchecked Sendable {
    /// Opens for append, creating the file and its directory when missing
    func openForAppend(_ path: String) throws -> Int32 {
        try FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true,
        )
        let fd = Darwin.open(path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw posixError() }
        return fd
    }

    func size(_ fd: Int32) throws -> Int {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw posixError() }
        return Int(info.st_size)
    }

    /// Reads the last byte through a separate descriptor, since an append-only one can't read
    func lastByte(_ path: String, size: Int) throws -> UInt8 {
        let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw posixError() }
        defer { Darwin.close(fd) }
        var byte: UInt8 = 0
        guard pread(fd, &byte, 1, off_t(size - 1)) == 1 else { throw posixError() }
        return byte
    }

    /// Returns the bytes written, or -1 with `errno` set
    func write(_ fd: Int32, _ bytes: UnsafeRawPointer, _ count: Int) -> Int {
        Darwin.write(fd, bytes, count)
    }

    func close(_ fd: Int32) {
        Darwin.close(fd)
    }

    func rename(_ from: String, _ to: String) throws {
        guard Darwin.rename(from, to) == 0 else { throw posixError() }
    }

    func unlink(_ path: String) throws {
        guard Darwin.unlink(path) == 0 else { throw posixError() }
    }

    func directoryEntries(_ directory: String) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
    }
}

func posixError(_ code: Int32 = errno) -> POSIXError {
    POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
}
