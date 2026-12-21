#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation

/// How hard a sync pushes a Stem to the disk (ShowRecorder #602).
public enum StemSyncStrength: Sendable, Equatable {
    /// `fsync`: the file reaches the Drive, which may still hold it in its own write cache.
    case plain
    /// `fcntl(F_FULLFSYNC)` on Apple platforms: the Drive also empties its own write cache, for every file on it. Linux has
    /// no `F_FULLFSYNC`, so there `.full` is a plain `fsync`.
    case full
}

/// What a sync did.
public enum StemSyncOutcome: Sendable, Equatable {
    /// The sync asked for was done.
    case synced
    /// `.full` was asked for, the Drive refused it with `errno` (`ENOTSUP` or `EINVAL`, as some file systems and USB sticks
    /// do), and a plain `fsync` was done instead. The Drive's own cache may still hold the data.
    case fellBack(errno: Int32)
}

/// Why a sync didn't happen.
public enum StemSyncError: Error, Sendable, Equatable {
    /// The handle was closed: nothing is synced, and its descriptor number is never used again.
    case closed
    /// `dup`, `fsync` or `fcntl` failed with `errno`.
    case failed(errno: Int32)
}

/// The system calls a `StemSyncHandle` makes, each returning 0 or the `errno` it failed with. Tests swap them to force errors
/// or a sync that never returns; `.system` is the real one.
public struct StemSyncCalls: Sendable {
    /// `fsync(fd)`.
    public var plain: @Sendable (_ fd: Int32) -> Int32
    /// `fcntl(fd, F_FULLFSYNC)` on Apple platforms; `fsync(fd)` on Linux, which has no `F_FULLFSYNC`.
    public var full: @Sendable (_ fd: Int32) -> Int32
    /// `close(fd)`.
    public var close: @Sendable (_ fd: Int32) -> Int32

    public init(
        plain: @escaping @Sendable (_ fd: Int32) -> Int32, full: @escaping @Sendable (_ fd: Int32) -> Int32,
        close: @escaping @Sendable (_ fd: Int32) -> Int32 = StemSyncCalls.system.close
    ) {
        self.plain = plain
        self.full = full
        self.close = close
    }

    public static let system = StemSyncCalls(
        plain: { fd in fsync(fd) == 0 ? 0 : errno },
        full: { fd in
            #if canImport(Darwin)
            fcntl(fd, F_FULLFSYNC) == -1 ? errno : 0
            #else
            fsync(fd) == 0 ? 0 : errno  // Linux has no F_FULLFSYNC.
            #endif
        },
        close: { fd in systemClose(fd) == 0 ? 0 : errno })
}

/// The `close` of the platform's C library, named so `StemSyncCalls.close` doesn't shadow it.
@inline(__always) private func systemClose(_ fd: Int32) -> Int32 {
    #if canImport(Darwin)
    Darwin.close(fd)
    #elseif canImport(Glibc)
    Glibc.close(fd)
    #else
    Musl.close(fd)
    #endif
}

/// A Stem's own descriptor for syncing it off the writer thread (ShowRecorder #602): a `dup()` of the writer's, so the
/// writer's `finalize` closing its file can't close this one, or hand its number to another file mid-sync.
///
/// Owned by one thread at a time (the syncer), which calls `sync` and then `close` once. Closing twice is harmless; a sync
/// after `close` throws `.closed` and makes no system call. One that is never closed closes when it is released. A sync that
/// never returns keeps its descriptor, and the file, open.
public final class StemSyncHandle: @unchecked Sendable {
    private let fd: Int32
    private let calls: StemSyncCalls
    private var isClosed = false

    /// A handle on a `dup()` of `descriptor`, which stays the caller's to close.
    public init(duplicating descriptor: Int32, calls: StemSyncCalls = .system) throws {
        let copy = dup(descriptor)
        guard copy >= 0 else { throw StemSyncError.failed(errno: errno) }
        fd = copy
        self.calls = calls
    }

    deinit {
        if !isClosed { _ = calls.close(fd) }
    }

    /// Pushes the file to the disk. A `.full` sync the Drive refuses with `ENOTSUP` or `EINVAL` falls back to a plain
    /// `fsync` and says so; any other error is thrown. An interrupted call is made again.
    @discardableResult
    public func sync(_ strength: StemSyncStrength) throws -> StemSyncOutcome {
        guard !isClosed else { throw StemSyncError.closed }
        switch strength {
        case .plain:
            try check(retrying(calls.plain))
            return .synced
        case .full:
            let result = retrying(calls.full)
            guard result == ENOTSUP || result == EINVAL else {
                try check(result)
                return .synced
            }
            try check(retrying(calls.plain))
            return .fellBack(errno: result)
        }
    }

    /// Closes the descriptor, once.
    public func close() {
        guard !isClosed else { return }
        isClosed = true
        _ = calls.close(fd)
    }

    private func retrying(_ call: (Int32) -> Int32) -> Int32 {
        var result: Int32
        repeat { result = call(fd) } while result == EINTR
        return result
    }

    private func check(_ result: Int32) throws {
        if result != 0 { throw StemSyncError.failed(errno: result) }
    }
}
