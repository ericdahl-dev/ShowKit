#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
@testable import BroadcastWave
import Foundation
import Testing

/// What a sync handle asked of the system, and what each call answers. Fakes `StemSyncCalls` (ShowRecorder #602).
final class RecordedSyncCalls: @unchecked Sendable {
    enum Kind: Equatable { case plain, full, close }

    private let lock = NSLock()
    private var log: [(kind: Kind, fd: Int32)] = []
    private var answers: [Kind: [Int32]] = [:]

    /// `kind` answers these, in order, then 0.
    func script(_ kind: Kind, _ results: [Int32]) { lock.withLock { answers[kind] = results } }

    var kinds: [Kind] { lock.withLock { log.map(\.kind) } }
    var descriptors: [Int32] { lock.withLock { log.map(\.fd) } }

    private func answer(_ kind: Kind, _ fd: Int32) -> Int32 {
        lock.withLock {
            log.append((kind, fd))
            guard var queue = answers[kind], !queue.isEmpty else { return 0 }
            let next = queue.removeFirst()
            answers[kind] = queue
            return next
        }
    }

    /// Records each call and answers as scripted. `close` really closes, so no descriptor is left open.
    var calls: StemSyncCalls {
        StemSyncCalls(
            plain: { [self] in answer(.plain, $0) }, full: { [self] in answer(.full, $0) },
            close: { [self] fd in _ = answer(.close, fd); return StemSyncCalls.system.close(fd) })
    }
}

/// Counts flushes of a `StemWriter`.
final class FlushCount: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func note() { lock.withLock { value += 1 } }
    var count: Int { lock.withLock { value } }
}

/// Sizes written without a flush, and syncing a Stem from another thread through its own descriptor (ShowRecorder #602).
@Suite("Writing sizes and syncing a Stem")
struct StemSyncTests {
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "StemSyncTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    static let rates = [44_100, 48_000, 88_200, 96_000]

    static func info(rate: Int, channels: Int = 1) -> StemWriter.Info {
        StemWriter.Info(
            sampleRate: rate, description: "USB 01", originator: "ShowRecorder", timeReference: 0,
            originationDate: Date(timeIntervalSince1970: 0), channels: channels)
    }

    static func samples(_ count: Int) -> [Float] { (0..<count).map { Float($0 % 100_000) / 8_388_608 } }

    static func bytes(_ url: URL) throws -> [UInt8] { Array(try Data(contentsOf: url)) }

    static func uint32(_ bytes: [UInt8], at offset: Int) -> UInt64 {
        bytes[offset..<offset + 4].reversed().reduce(0) { $0 << 8 | UInt64($1) }
    }

    static func uint64(_ bytes: [UInt8], at offset: Int) -> UInt64 {
        bytes[offset..<offset + 8].reversed().reduce(0) { $0 << 8 | UInt64($1) }
    }

    /// A writer whose flushes are counted.
    func writer(_ name: String, rate: Int, channels: Int = 1, rf64Threshold: UInt64 = StemWriter.maxRIFFSize) throws
        -> (url: URL, writer: StemWriter, flushes: FlushCount) {
        let url = folder.appending(path: name)
        let writer = try StemWriter(url: url, info: Self.info(rate: rate, channels: channels), rf64Threshold: rf64Threshold)
        let flushes = FlushCount()
        writer.flush = { _ in flushes.note() }
        return (url, writer, flushes)
    }

    // MARK: - writeSizes

    @Test("Written sizes read back in a plain RIFF Stem, mono and stereo, with no flush", arguments: rates, [1, 2])
    func riffSizesWithoutFlush(rate: Int, channels: Int) throws {
        let (url, writer, flushes) = try writer("riff-\(rate)-\(channels).wav", rate: rate, channels: channels)
        // A quarter second: an odd number of bytes in a mono Stem at 44.1 kHz.
        let frames = rate / 4
        try Self.samples(frames * channels).withUnsafeBufferPointer { try writer.append($0) }

        let declared = try writer.writeSizes()

        let bytes = try Self.bytes(url)
        let dataBytes = UInt64(frames * channels * StemWriter.bytesPerSample)
        #expect(declared == UInt64(frames))
        #expect(flushes.count == 0, "writeSizes doesn't flush")
        #expect(String(decoding: bytes[0..<4], as: UTF8.self) == "RIFF")
        #expect(Self.uint32(bytes, at: 4) == UInt64(bytes.count - 8), "the RIFF size covers the whole file")
        #expect(Self.uint32(bytes, at: StemWriter.dataStart - 4) == dataBytes, "the data size covers every sample")
        let stem = try StemFile.inspect(url)
        #expect(stem.declaredBytes == dataBytes)
        #expect(stem.frameCount == UInt64(frames))
        #expect(writer.committedFrameCount == 0, "nothing is committed until a sync says so")
    }

    @Test("Written sizes read back in an RF64 Stem's ds64, with no flush after the promotion", arguments: rates, [1, 2])
    func rf64SizesWithoutFlush(rate: Int, channels: Int) throws {
        // Promoted as soon as there is audio, so RF64 is checked without writing 4 GB.
        let (url, writer, flushes) = try writer(
            "rf64-\(rate)-\(channels).wav", rate: rate, channels: channels, rf64Threshold: UInt64(StemWriter.dataStart))
        let frames = rate / 4
        try Self.samples(frames * channels).withUnsafeBufferPointer { try writer.append($0) }
        #expect(writer.isRF64)
        let flushesAfterPromotion = flushes.count
        try Self.samples(frames * channels).withUnsafeBufferPointer { try writer.append($0) }

        let declared = try writer.writeSizes()

        let bytes = try Self.bytes(url)
        let dataBytes = UInt64(2 * frames * channels * StemWriter.bytesPerSample)
        #expect(declared == UInt64(2 * frames))
        #expect(flushes.count == flushesAfterPromotion, "writeSizes doesn't flush")
        #expect(String(decoding: bytes[0..<4], as: UTF8.self) == "RF64")
        #expect(Self.uint32(bytes, at: 4) == 0xFFFF_FFFF)
        #expect(Self.uint64(bytes, at: 20) == UInt64(bytes.count - 8), "ds64 RIFF size covers the whole file")
        #expect(Self.uint64(bytes, at: 28) == dataBytes, "ds64 data size covers every sample")
        #expect(Self.uint64(bytes, at: 36) == UInt64(2 * frames), "ds64 sample count is every frame")
        #expect(try StemFile.inspect(url).frameCount == UInt64(2 * frames))
    }

    @Test("Writing carries on at the end after writeSizes", arguments: rates)
    func writingCarriesOn(rate: Int) throws {
        let (url, writer, _) = try writer("on-\(rate).wav", rate: rate)
        let samples = Self.samples(rate / 2)
        try Array(samples.prefix(rate / 4)).withUnsafeBufferPointer { try writer.append($0) }
        try writer.writeSizes()
        try Array(samples.dropFirst(rate / 4)).withUnsafeBufferPointer { try writer.append($0) }
        try writer.finalize()

        #expect(try StemWriter.readSamples(url: url, frames: 0..<(rate / 2)) == samples)
    }

    @Test("Finalizing still flushes, once, with the final sizes in place, and closes", arguments: rates)
    func finalizeFlushes(rate: Int) throws {
        let (url, writer, _) = try writer("final-\(rate).wav", rate: rate)
        let flushes = FlushCount()
        // What the file declared at the moment of the flush: the final sizes, or the flush protects the old ones.
        nonisolated(unsafe) var declaredAtFlush: UInt64?
        writer.flush = { _ in
            declaredAtFlush = (try? StemFile.inspect(url))?.declaredBytes
            flushes.note()
        }
        try Self.samples(rate / 4).withUnsafeBufferPointer { try writer.append($0) }

        try writer.finalize()

        #expect(flushes.count == 1)
        #expect(declaredAtFlush == UInt64(rate / 4 * StemWriter.bytesPerSample), "flushed with its final sizes in place")
        #expect(throws: (any Error).self) { try writer.finalize() }
    }

    @Test("finalizeWithoutFlush writes the final sizes and closes, with no flush", arguments: rates)
    func finalizeWithoutFlush(rate: Int) throws {
        let (url, writer, flushes) = try writer("nofl-\(rate).wav", rate: rate)
        try Self.samples(rate / 4).withUnsafeBufferPointer { try writer.append($0) }

        try writer.finalizeWithoutFlush()

        #expect(flushes.count == 0, "the syncer, not finalize, flushes (ShowRecorder #602)")
        #expect(try StemFile.inspect(url).frameCount == UInt64(rate / 4))
        // Closed: a second finalize has no open file to write to.
        #expect(throws: (any Error).self) { try writer.finalizeWithoutFlush() }
    }

    @Test("A finalized Stem hands out no sync handle, flushed or not", arguments: [true, false])
    func noHandleAfterFinalize(flushing: Bool) throws {
        let (_, writer, _) = try writer("closed-\(flushing).wav", rate: 48_000)
        #expect(try writer.syncHandle() != nil)
        if flushing { try writer.finalize() } else { try writer.finalizeWithoutFlush() }

        #expect(try writer.syncHandle() == nil)
    }

    @Test("Committing a header still flushes, and moves the committed count", arguments: rates)
    func commitHeaderFlushes(rate: Int) throws {
        let (_, writer, flushes) = try writer("commit-\(rate).wav", rate: rate)
        try Self.samples(rate / 4).withUnsafeBufferPointer { try writer.append($0) }

        try writer.commitHeader()

        #expect(flushes.count == 1)
        #expect(writer.committedFrameCount == UInt64(rate / 4))
    }

    // MARK: - Sync handle

    @Test("A sync handle still syncs the Stem after the writer has closed it")
    func handleOutlivesWriter() throws {
        let (url, writer, _) = try writer("outlive.wav", rate: 48_000)
        try Self.samples(12_000).withUnsafeBufferPointer { try writer.append($0) }
        let handle = try #require(try writer.syncHandle())
        try writer.writeSizes()
        try writer.finalize()

        // The real fsync, on the handle's own descriptor: the writer's is closed.
        #expect(try handle.sync(.plain) == .synced)
        handle.close()
        #expect(try StemFile.inspect(url).frameCount == 12_000)
    }

    @Test("A sync handle uses its own descriptor, not the writer's")
    func handleHasOwnDescriptor() throws {
        let recorded = RecordedSyncCalls()
        let (_, writer, _) = try writer("own.wav", rate: 48_000)
        writer.syncCalls = recorded.calls
        let first = try #require(try writer.syncHandle())
        let second = try #require(try writer.syncHandle())
        try first.sync(.plain)
        try second.sync(.plain)
        try writer.finalize()

        let fds = recorded.descriptors
        #expect(fds.count == 2)
        #expect(fds[0] != fds[1], "each handle is its own dup()")
        // Still open after the writer closed: fcntl answers for it.
        #expect(fcntl(fds[0], F_GETFD) != -1)
        first.close()
        second.close()
    }

    @Test(".full asks for the full sync (F_FULLFSYNC on Apple platforms), not a plain fsync")
    func fullCallsFull() throws {
        let recorded = RecordedSyncCalls()
        let (_, writer, _) = try writer("full.wav", rate: 96_000)
        writer.syncCalls = recorded.calls
        let handle = try #require(try writer.syncHandle())

        #expect(try handle.sync(.full) == .synced)
        #expect(recorded.kinds == [.full])
        #expect(try handle.sync(.plain) == .synced)
        #expect(recorded.kinds == [.full, .plain])
        handle.close()
    }

    @Test("A full sync that fails for any reason gets a plain fsync, and the handle says it fell back",
          arguments: [ENOTSUP, EINVAL, ENOTTY, EIO])
    func failedFullFallsBack(failure: Int32) throws {
        let recorded = RecordedSyncCalls()
        recorded.script(.full, [failure])
        let (_, writer, _) = try writer("refused-\(failure).wav", rate: 88_200)
        writer.syncCalls = recorded.calls
        let handle = try #require(try writer.syncHandle())

        #expect(try handle.sync(.full) == .fellBack(errno: failure))
        #expect(recorded.kinds == [.full, .plain])
        handle.close()
    }

    @Test("A fallback whose fsync fails throws the fsync's error", arguments: [ENOTSUP, ENOTTY, EIO])
    func failedFallbackThrows(failure: Int32) throws {
        let recorded = RecordedSyncCalls()
        recorded.script(.full, [failure])
        recorded.script(.plain, [ENOSPC])
        let (_, writer, _) = try writer("fallback-\(failure).wav", rate: 48_000)
        writer.syncCalls = recorded.calls
        let handle = try #require(try writer.syncHandle())

        #expect(throws: StemSyncError.failed(errno: ENOSPC)) { try handle.sync(.full) }
        #expect(recorded.kinds == [.full, .plain])
        handle.close()
    }

    @Test("An interrupted sync is made again")
    func interruptedRetries() throws {
        let recorded = RecordedSyncCalls()
        recorded.script(.plain, [EINTR, EINTR])
        let (_, writer, _) = try writer("eintr.wav", rate: 48_000)
        writer.syncCalls = recorded.calls
        let handle = try #require(try writer.syncHandle())

        #expect(try handle.sync(.plain) == .synced)
        #expect(recorded.kinds == [.plain, .plain, .plain])
        handle.close()
    }

    @Test("An interrupted full sync is made again, and so is an interrupted fallback")
    func interruptedFullRetries() throws {
        let recorded = RecordedSyncCalls()
        recorded.script(.full, [EINTR, 0, EINTR, EIO])
        recorded.script(.plain, [EINTR, 0])
        let (_, writer, _) = try writer("eintr-full.wav", rate: 96_000)
        writer.syncCalls = recorded.calls
        let handle = try #require(try writer.syncHandle())

        #expect(try handle.sync(.full) == .synced)
        #expect(recorded.kinds == [.full, .full])
        #expect(try handle.sync(.full) == .fellBack(errno: EIO))
        #expect(recorded.kinds == [.full, .full, .full, .full, .plain, .plain])
        handle.close()
    }

    @Test("A handle that is never closed closes its descriptor when it is released")
    func releaseCloses() throws {
        let recorded = RecordedSyncCalls()
        let (_, writer, _) = try writer("release.wav", rate: 44_100)
        writer.syncCalls = recorded.calls
        func syncAndDrop() throws {
            let handle = try #require(try writer.syncHandle())
            try handle.sync(.plain)
        }
        try syncAndDrop()

        #expect(recorded.kinds == [.plain, .close])
        try writer.finalize()
    }

    @Test("A handle syncs from another thread while the writer keeps writing, and the Stem ends whole", arguments: rates)
    func syncWhileWriting(rate: Int) throws {
        let (url, writer, _) = try writer("busy-\(rate).wav", rate: rate, channels: 2)
        let handle = try #require(try writer.syncHandle())
        let stop = FlushCount()
        let syncs = FlushCount()
        let failures = FlushCount()
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            while stop.count == 0 {
                if (try? handle.sync(.full)) == nil { failures.note() }
                syncs.note()
            }
            handle.close()
            finished.signal()
        }
        let block = Self.samples(rate / 50 * 2)
        var frames = 0
        while frames < rate || syncs.count < 3 {
            try block.withUnsafeBufferPointer { try writer.append($0) }
            frames += rate / 50
            if frames % (rate / 10) == 0 { try writer.writeSizes() }
        }
        stop.note()
        finished.wait()
        try writer.finalizeWithoutFlush()

        #expect(failures.count == 0)
        let stem = try StemFile.inspect(url)
        #expect(stem.frameCount == UInt64(frames))
        #expect(stem.framesOnDisk == UInt64(frames))
        #expect(try StemWriter.readSamples(url: url, frames: 0..<(rate / 50)) == block)
    }

    @Test("A handle closes its descriptor once, and a sync after that makes no system call")
    func closesOnce() throws {
        let recorded = RecordedSyncCalls()
        let (_, writer, _) = try writer("close.wav", rate: 48_000)
        writer.syncCalls = recorded.calls
        let handle = try #require(try writer.syncHandle())

        handle.close()
        handle.close()

        #expect(throws: StemSyncError.closed) { try handle.sync(.plain) }
        #expect(recorded.kinds == [.close])
        try writer.finalize()
    }

    #if canImport(Darwin)
    @Test("A real full sync of a Stem on this Mac's disk succeeds")
    func realFullSync() throws {
        let (_, writer, _) = try writer("real.wav", rate: 48_000)
        try Self.samples(4_800).withUnsafeBufferPointer { try writer.append($0) }
        try writer.writeSizes()
        let handle = try #require(try writer.syncHandle())
        #expect(try handle.sync(.full) == .synced)
        handle.close()
        try writer.finalize()
    }
    #endif

    // MARK: - Stereo pair, sinks with no file

    @Test("A stereo pair's lanes write the file's sizes and hand out a handle on its file", arguments: rates)
    func stereoLanesForward(rate: Int) throws {
        let (url, writer, flushes) = try writer("pair-\(rate).wav", rate: rate, channels: 2)
        let recorded = RecordedSyncCalls()
        writer.syncCalls = recorded.calls
        let lanes = StereoPair.lanes(writingTo: writer)
        let frames = rate / 4
        try Self.samples(frames).withUnsafeBufferPointer { try lanes.left.append($0) }
        try Self.samples(frames).withUnsafeBufferPointer { try lanes.right.append($0) }
        // The left lane runs ahead: those frames aren't in the file yet.
        try Self.samples(100).withUnsafeBufferPointer { try lanes.left.append($0) }

        let declared = try lanes.left.writeSizes()
        let handle = try #require(try lanes.right.syncHandle())
        try handle.sync(.full)

        #expect(declared == UInt64(frames), "only the frames in the file, not the lane's held ones")
        #expect(flushes.count == 0)
        #expect(try StemFile.inspect(url).declaredBytes == UInt64(frames * 2 * StemWriter.bytesPerSample))
        #expect(recorded.kinds == [.full])
        handle.close()
        try lanes.left.finalizeWithoutFlush()
        #expect(flushes.count == 0, "the lanes finalize their file without a flush")
        #expect(try lanes.right.syncHandle() == nil, "the file is closed")
        #expect(try StemFile.inspect(url).frameCount == UInt64(frames + 100), "the lane ahead keeps its audio")
    }

    @Test("A stereo pair's lanes finalize their file with its flush")
    func stereoLanesFlush() throws {
        let (_, writer, flushes) = try writer("pair-flush.wav", rate: 48_000, channels: 2)
        let lanes = StereoPair.lanes(writingTo: writer)
        try Self.samples(4_800).withUnsafeBufferPointer { try lanes.left.append($0) }
        try Self.samples(4_800).withUnsafeBufferPointer { try lanes.right.append($0) }

        try lanes.right.finalize()

        #expect(flushes.count == 1)
    }

    @Test("A sink with no file covers nothing on disk, has nothing to sync, and finalizes with its own finalize")
    func sinkWithNoFile() throws {
        final class Counting: StemSink {
            var frameCount: UInt64 = 7
            var finalizes = 0
            func append(_ samples: UnsafeBufferPointer<Float>) throws { frameCount += UInt64(samples.count) }
            func commitHeader() throws {}
            func finalize() throws { finalizes += 1 }
            func setMarkers(_ markers: [StemMarker]) throws -> Int { markers.count }
        }
        let counting = Counting()
        let sink: any StemSink = counting
        #expect(try sink.writeSizes() == 0, "nothing covered on disk")
        #expect(try sink.syncHandle() == nil)
        try sink.finalizeWithoutFlush()
        #expect(counting.finalizes == 1)
    }
}
