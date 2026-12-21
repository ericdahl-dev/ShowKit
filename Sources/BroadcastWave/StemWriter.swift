import Foundation

/// Writes one 24-bit Broadcast WAV file: a Stem (ADR 0001). A Stem is mono, except a stereo pair recorded as one file
/// (#1088), whose samples arrive and are stored interleaved (left, right, left, right ...). Frames count both together.
///
/// Not real-time safe; used on the writer thread. Samples arrive as 32-bit float and are
/// converted as `x × 2²³`, rounded and clamped to the 24-bit range.
///
/// A Stem starts as plain RIFF/WAVE with a 28-byte `JUNK` chunk reserved right after `WAVE`.
/// Just before the RIFF size would pass the 32-bit limit (about 8 hours at 48 kHz), the Stem is
/// promoted to RF64 (EBU Tech 3306): `RIFF` becomes `RF64`, `JUNK` becomes `ds64` holding the
/// 64-bit sizes, and the 32-bit RIFF and data sizes are set to 0xFFFFFFFF. The Take keeps
/// recording into the same file with no gap.
public final class StemWriter: StemSink {
    public struct Info: Sendable {
        public var sampleRate: Int
        /// The Source name, stored as the bext description.
        public var description: String
        public var originator: String
        /// Samples since local midnight at the start of the Take. Identical across a Take's Stems.
        public var timeReference: UInt64
        public var originationDate: Date
        /// 1 for a mono Stem, 2 for a stereo pair in one file (#1088).
        public var channels: Int

        public init(
            sampleRate: Int, description: String, originator: String, timeReference: UInt64, originationDate: Date, channels: Int = 1
        ) {
            self.sampleRate = sampleRate
            self.description = description
            self.originator = originator
            self.timeReference = timeReference
            self.originationDate = originationDate
            self.channels = channels
        }

        /// This info with another Source name as the description.
        public func described(_ description: String) -> Info {
            var copy = self
            copy.description = description
            return copy
        }
    }

    public let url: URL
    /// 1 for a mono Stem, 2 for a stereo pair (#1088).
    public let channels: Int
    /// Bytes in one frame: a 24-bit sample per channel.
    public var bytesPerFrame: Int { Self.bytesPerSample * channels }
    /// Frames written so far: one sample per channel each.
    public private(set) var frameCount: UInt64 = 0
    /// Samples the last header commit flushed to disk.
    public private(set) var committedFrameCount: UInt64 = 0

    /// Whether the Stem has been promoted to RF64.
    private(set) var isRF64 = false

    private let handle: FileHandle
    /// How the file is pushed to disk: `fsync`. Swappable so a test can see when it is asked (#602).
    var flush: (FileHandle) throws -> Void = { try $0.synchronize() }
    private var bytes: [UInt8] = []
    private let dataSizeOffset: UInt64
    private let markerRegionOffset: UInt64
    /// The RIFF size (bytes after the size field) a plain RIFF Stem must stay below.
    /// 0xFFFFFFFF itself is RF64's "see ds64" value, so it is never written as a real size.
    private let rf64Threshold: UInt64

    public convenience init(url: URL, info: Info) throws {
        try self.init(url: url, info: info, rf64Threshold: Self.maxRIFFSize)
    }

    /// `rf64Threshold` is the RIFF size at which the Stem is promoted to RF64. Tests lower it
    /// so promotion can be checked without writing 4 GB.
    init(url: URL, info: Info, rf64Threshold: UInt64) throws {
        precondition(rf64Threshold <= Self.maxRIFFSize)
        precondition(info.channels >= 1)
        self.url = url
        channels = info.channels
        self.rf64Threshold = rf64Threshold
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: url.path])
        }
        handle = try FileHandle(forWritingTo: url)
        let header = Self.header(info: info)
        try handle.write(contentsOf: header.bytes)
        dataSizeOffset = UInt64(header.dataSizeOffset)
        markerRegionOffset = UInt64(header.markerRegionOffset)
    }

    /// A new Stem, or, when `frames` is given, the Stem at `url` reopened to carry on after its first
    /// `frames` samples (for a Destination that failed and came back). Anything past those samples
    /// (a half-written sample, a padding byte) is cut off.
    public static func open(url: URL, info: Info, resumingAt frames: UInt64?) throws -> StemWriter {
        // Nothing to keep at 0: the file may be empty or torn, with no header to write after (#880).
        guard let frames, frames > 0 else { return try StemWriter(url: url, info: info) }
        return try StemWriter(resuming: url, info: info, frameCount: frames, rf64Threshold: maxRIFFSize)
    }

    private init(resuming url: URL, info: Info, frameCount: UInt64, rf64Threshold: UInt64) throws {
        self.url = url
        // The file's own header says how many channels it has: a resumed or reopened stereo Stem stays stereo whatever the
        // caller's Info says, so its frames are never cut at a mono length (#1088).
        channels = (try? StemFile.inspect(url))?.channelCount ?? info.channels
        self.rf64Threshold = rf64Threshold
        handle = try FileHandle(forUpdating: url)
        let header = Self.header(info: info)
        dataSizeOffset = UInt64(header.dataSizeOffset)
        markerRegionOffset = UInt64(header.markerRegionOffset)
        let end = UInt64(header.bytes.count) + frameCount * UInt64(Self.bytesPerSample * channels)
        try handle.truncate(atOffset: end)
        try handle.seek(toOffset: 0)
        isRF64 = try handle.read(upToCount: 4) == Data("RF64".utf8)
        try handle.seek(toOffset: end)
        self.frameCount = frameCount
        committedFrameCount = frameCount
    }

    /// Replaces the bext description (the Source name) in place; the audio and everything else are untouched.
    public func setDescription(_ description: String) throws {
        let end = try handle.offset()
        // The bext body sits just before the reserved Marker region, description first.
        try handle.seek(toOffset: markerRegionOffset - Self.bextBodySize)
        try handle.write(contentsOf: Self.fixed(description, 256))
        try handle.seek(toOffset: end)
    }

    /// Writes `markers` as `cue ` points with `LIST/adtl` labels into the region reserved before the
    /// audio, replacing any written before. The region is rewritten in place, so Markers are as
    /// crash-safe as the chunk sizes: they're on disk from the next header commit.
    ///
    /// Returns how many Markers fit. The region holds a few hundred; any that don't fit are left out
    /// of the Stem (newest first) and stay in the Take's metadata.
    @discardableResult
    public func setMarkers(_ markers: [StemMarker]) throws -> Int {
        // The largest prefix of `markers` that fits (binary search; the region size grows with count).
        var low = 0, high = markers.count
        while low < high {
            let mid = (low + high + 1) / 2
            if Self.markerRegion(Array(markers.prefix(mid))) != nil { low = mid } else { high = mid - 1 }
        }
        let region = Self.markerRegion(Array(markers.prefix(low))) ?? Self.markerRegion([])!
        let end = try handle.offset()
        try handle.seek(toOffset: markerRegionOffset)
        try handle.write(contentsOf: region)
        try handle.seek(toOffset: end)
        return low
    }

    private func encode(_ samples: UnsafeBufferPointer<Float>) {
        bytes.removeAll(keepingCapacity: true)
        bytes.reserveCapacity(samples.count * Self.bytesPerSample)
        for sample in samples {
            let value = Int32(max(-8_388_608, min(8_388_607, (Double(sample) * 8_388_608).rounded())))
            bytes.append(UInt8(truncatingIfNeeded: value))
            bytes.append(UInt8(truncatingIfNeeded: value >> 8))
            bytes.append(UInt8(truncatingIfNeeded: value >> 16))
        }
    }

    /// Replaces samples already written, starting at `frame`, without moving the write position.
    /// Used by Repair to fill a Gap in place. A stereo Stem's samples are interleaved.
    public func overwrite(_ samples: UnsafeBufferPointer<Float>, atFrame frame: UInt64) throws {
        precondition(samples.count % channels == 0, "a stereo Stem takes whole frames")
        precondition(frame + UInt64(samples.count / channels) <= frameCount, "overwrite past the end of the Stem")
        encode(samples)
        let end = try handle.offset()
        try handle.seek(toOffset: UInt64(Self.dataStart) + frame * UInt64(bytesPerFrame))
        try handle.write(contentsOf: bytes)
        try handle.seek(toOffset: end)
    }

    /// Reopens the Stem at `url` to write into it again: `overwrite` over its Gaps, `append` after its
    /// last whole sample. The header is kept as it is; only the sizes are rewritten at `finalize`.
    public static func reopen(url: URL) throws -> StemWriter {
        let stem = try StemFile.inspect(url)
        // A Stem a DAW re-saved can start its audio later than this writer's header does. Writing at this writer's offsets
        // would cut it short and write over the start of its audio (#881): refused, nothing is touched.
        guard stem.dataStart == UInt64(dataStart) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [
                NSFilePathErrorKey: url.path, NSLocalizedDescriptionKey: "\(url.lastPathComponent) was saved by another program and can't be edited here."])
        }
        let frames = stem.framesOnDisk
        // A resumed Stem keeps its own header, so this Info is only used to find where the sizes and
        // Marker region are, and is the same for every Stem.
        let info = Info(
            sampleRate: 48_000, description: "", originator: "", timeReference: 0, originationDate: Date(timeIntervalSince1970: 0),
            channels: stem.channelCount)
        // Not `open`: a readable Stem with no samples yet keeps its header too, rather than this placeholder Info.
        return try StemWriter(resuming: url, info: info, frameCount: frames, rf64Threshold: maxRIFFSize)
    }

    /// The samples of `frames` (counted from the start of the Stem) in the Stem at `url`, as Floats in
    /// -1...1, interleaved for a stereo Stem. Frames past the end of the Stem read as silence. Works on plain RIFF and RF64
    /// Stems alike.
    public static func readSamples(url: URL, frames: Range<Int>) throws -> [Float] {
        let stem = try StemFile.inspect(url)
        let channels = stem.channelCount
        var out = [Float](repeating: 0, count: frames.count * channels)
        let available = frames.clamped(to: 0..<Int(stem.framesOnDisk))
        guard !available.isEmpty else { return out }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let bytesPerFrame = stem.bytesPerFrame
        try handle.seek(toOffset: stem.dataStart + UInt64(available.lowerBound * bytesPerFrame))
        let data = [UInt8](try handle.read(upToCount: available.count * bytesPerFrame) ?? Data())
        let first = (available.lowerBound - frames.lowerBound) * channels
        for index in 0..<min(available.count * channels, data.count / bytesPerSample) {
            let base = index * bytesPerSample
            let raw = Int32(data[base]) | Int32(data[base + 1]) << 8 | Int32(data[base + 2]) << 16
            out[first + index] = Float((raw << 8) >> 8) / 8_388_608  // sign-extend 24 bits
        }
        return out
    }

    /// Bytes in one 24-bit sample: the one place that figure lives.
    public static let bytesPerSample = 3

    /// Where the audio starts in every Stem, plain RIFF or RF64: the header is the same length for all of them.
    /// Where the samples start in a Stem this writer makes: the header is a fixed size whatever the Info.
    public static let dataStart = header(info: Info(sampleRate: 48_000, description: "", originator: "", timeReference: 0, originationDate: Date(timeIntervalSince1970: 0))).bytes.count

    /// Appends samples, interleaved for a stereo Stem. Values outside -1...1 are clamped.
    public func append(_ samples: UnsafeBufferPointer<Float>) throws {
        precondition(samples.count % channels == 0, "a stereo Stem takes whole frames")
        encode(samples)
        try promoteIfNeeded(riffEnd: try handle.offset() + UInt64(bytes.count))
        try handle.write(contentsOf: bytes)
        frameCount += UInt64(samples.count / channels)
    }

    /// Rewrites the chunk sizes to cover every sample appended so far and flushes to disk.
    /// If the app dies later, the file still plays up to this point. Repair and other one-off writers use it; the Take
    /// writer writes the sizes with `writeSizes()` and leaves the flush to its syncer (ShowRecorder #602).
    public func commitHeader() throws {
        let frames = try writeSizes()
        try flush(handle)
        committedFrameCount = frames
    }

    /// Rewrites the chunk sizes (RIFF and data, or `ds64` in an RF64 Stem) to cover every frame appended so far, without
    /// flushing, and returns that frame count (ShowRecorder #602). The sizes are on the disk only once a sync of this file
    /// has finished after this call (`syncHandle()`). `committedFrameCount` doesn't move. Writing carries on at the end.
    @discardableResult
    public func writeSizes() throws -> UInt64 {
        let end = try handle.offset()
        let frames = frameCount
        try writeSizes(dataBytes: frames * UInt64(bytesPerFrame), riffEnd: end)
        try handle.seek(toOffset: end)
        return frames
    }

    /// How a sync handle reaches the disk: the real system calls, or a test's (ShowRecorder #602). Read when a handle is
    /// made.
    public var syncCalls: StemSyncCalls = .system

    /// Whether `finalize` has closed the file.
    private var isClosed = false

    /// A handle that syncs this Stem from another thread (ShowRecorder #602). It holds its own `dup()` of the file's
    /// descriptor, so it still syncs after `finalize` closes the file; whoever takes it closes it. Nil once the file is
    /// closed. Take it on the writer's thread, before finalize. The handle may then sync from another thread, but
    /// `close()` must not race a sync on the same handle.
    public func syncHandle() throws -> StemSyncHandle? {
        // Red stub: no closed check yet. A closed FileHandle's descriptor can't be read on Apple platforms, so stderr stands in.
        return try StemSyncHandle(duplicating: isClosed ? 2 : handle.fileDescriptor, calls: syncCalls)
    }

    /// Writes the final chunk sizes, flushes the file to disk and closes it. A Drive pulled right after a normal Stop would
    /// otherwise lose up to the last couple of seconds and the header that says how long the Stem is (#602). A flush that
    /// fails still closes the file, and the error goes to the caller.
    public func finalize() throws {
        try finish(flushing: false)  // Red stub: no flush yet.
    }

    /// `finalize` without its flush (ShowRecorder #602): writes the final chunk sizes and closes the file. For a writer
    /// whose Stem is synced off its thread through a handle taken before (`syncHandle()`): the sizes and the last samples
    /// are on the disk only once that handle's sync has finished after this call. A promotion to RF64 here (the pad byte
    /// reaching the limit) still flushes, as every promotion does.
    public func finalizeWithoutFlush() throws {
        try finish(flushing: false)
    }

    private func finish(flushing: Bool) throws {
        let dataBytes = frameCount * UInt64(bytesPerFrame)
        // A commitHeader or setMarkers that threw can leave the position inside the header (#878).
        // dataStart is the same for plain RIFF and RF64 Stems.
        try handle.seek(toOffset: UInt64(Self.dataStart) + dataBytes)
        if dataBytes % 2 == 1 {
            try promoteIfNeeded(riffEnd: try handle.offset() + 1)
            try handle.write(contentsOf: [0])
        }
        try writeSizes(dataBytes: dataBytes, riffEnd: try handle.offset())
        if flushing {
            do { try flush(handle) } catch {
                // The disk didn't take it: the error goes to the caller (the Copy fails), and the file is still closed.
                isClosed = true
                try? handle.close()
                throw error
            }
        }
        isClosed = true
        try handle.close()
    }

    /// RIFF size counts everything after its own field up to `riffEnd`; data size is the sample bytes.
    private func writeSizes(dataBytes: UInt64, riffEnd: UInt64) throws {
        if isRF64 {
            // One write: the ds64 RIFF size, data size and sample count change together.
            try handle.seek(toOffset: Self.ds64BodyOffset)
            try handle.write(contentsOf: ds64Sizes(dataBytes: dataBytes, riffEnd: riffEnd))
        } else {
            try handle.seek(toOffset: 4)
            try handle.write(contentsOf: UInt32(riffEnd - 8).littleEndianBytes)
            try handle.seek(toOffset: dataSizeOffset)
            try handle.write(contentsOf: UInt32(dataBytes).littleEndianBytes)
        }
    }

    /// Promotes the Stem to RF64 if a RIFF ending at `riffEnd` would reach the threshold.
    ///
    /// Promotion is also a header commit covering everything appended so far. It is ordered so
    /// that a crash between steps leaves a readable file:
    /// 1. One write of the first 48 bytes: `RF64`, 0xFFFFFFFF, `WAVE`, then `ds64` with the
    ///    current sizes over the reserved `JUNK`. The 32-bit data size is still correct here.
    /// 2. The 32-bit data size becomes 0xFFFFFFFF, deferring to ds64.
    /// Each step is one write within the first filesystem block, flushed before the next.
    private func promoteIfNeeded(riffEnd: UInt64) throws {
        guard !isRF64, riffEnd - 8 >= rf64Threshold else { return }
        let end = try handle.offset()
        var head: [UInt8] = Array("RF64".utf8) + UInt32.max.littleEndianBytes + Array("WAVE".utf8)
        head += Array("ds64".utf8) + UInt32(Self.ds64BodySize).littleEndianBytes
        head += ds64Sizes(dataBytes: frameCount * UInt64(bytesPerFrame), riffEnd: end)
        head += UInt32(0).littleEndianBytes  // table length
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: head)
        try flush(handle)
        try handle.seek(toOffset: dataSizeOffset)
        try handle.write(contentsOf: UInt32.max.littleEndianBytes)
        try flush(handle)
        try handle.seek(toOffset: end)
        isRF64 = true
    }

    /// The ds64 RIFF size, data size and sample count (frames: one per sample in a mono Stem).
    private func ds64Sizes(dataBytes: UInt64, riffEnd: UInt64) -> [UInt8] {
        (riffEnd - 8).littleEndianBytes + dataBytes.littleEndianBytes + frameCount.littleEndianBytes
    }

    // MARK: - Header

    static let maxRIFFSize = UInt64(UInt32.max)
    /// RIFF size, data size, sample count (8 bytes each) and table length (4 bytes).
    private static let ds64BodySize = 28
    private static let ds64BodyOffset: UInt64 = 20

    /// Bytes reserved before `data` for Markers (`cue ` and `LIST/adtl` chunks, padded with `JUNK`).
    static let markerRegionSize = 16_384

    /// The marker region for `markers`, exactly `markerRegionSize` bytes, or nil if they don't fit.
    static func markerRegion(_ markers: [StemMarker]) -> [UInt8]? {
        var out: [UInt8] = []
        if !markers.isEmpty {
            out += Array("cue ".utf8) + UInt32(4 + 24 * markers.count).littleEndianBytes
            out += UInt32(markers.count).littleEndianBytes
            for (index, marker) in markers.enumerated() {
                out += UInt32(index + 1).littleEndianBytes        // cue point id
                out += marker.position.littleEndianBytes          // play-order position
                out += Array("data".utf8)
                out += UInt32(0).littleEndianBytes + UInt32(0).littleEndianBytes  // chunk start, block start
                out += marker.position.littleEndianBytes          // sample offset
            }
            var labels: [UInt8] = Array("adtl".utf8)
            for (index, marker) in markers.enumerated() {
                let text = Array(marker.label.utf8) + [0]
                labels += Array("labl".utf8) + UInt32(4 + text.count).littleEndianBytes
                labels += UInt32(index + 1).littleEndianBytes + text
                if text.count % 2 == 1 { labels.append(0) }
            }
            out += Array("LIST".utf8) + UInt32(labels.count).littleEndianBytes + labels
        }
        let padding = markerRegionSize - out.count
        guard padding == 0 || padding >= 8 else { return nil }
        if padding > 0 {
            out += Array("JUNK".utf8) + UInt32(padding - 8).littleEndianBytes + [UInt8](repeating: 0, count: padding - 8)
        }
        return out
    }

    /// The bext body: EBU Tech 3285 v2 with no coding history.
    private static let bextBodySize: UInt64 = 602

    private static func header(info: Info) -> (bytes: [UInt8], dataSizeOffset: Int, markerRegionOffset: Int) {
        var out: [UInt8] = []
        out += Array("RIFF".utf8) + UInt32(0).littleEndianBytes + Array("WAVE".utf8)

        // Reserved for ds64, which must be the first chunk after WAVE (EBU Tech 3306).
        out += Array("JUNK".utf8) + UInt32(ds64BodySize).littleEndianBytes
        out += [UInt8](repeating: 0, count: ds64BodySize)

        // fmt: PCM, mono (or a stereo pair, #1088), 24-bit. The same size either way, so every Stem's audio starts at `dataStart`.
        let blockAlign = Self.bytesPerSample * info.channels
        out += Array("fmt ".utf8) + UInt32(16).littleEndianBytes
        out += UInt16(1).littleEndianBytes + UInt16(info.channels).littleEndianBytes
        out += UInt32(info.sampleRate).littleEndianBytes
        out += UInt32(info.sampleRate * blockAlign).littleEndianBytes
        out += UInt16(blockAlign).littleEndianBytes + UInt16(24).littleEndianBytes

        // bext (EBU Tech 3285 v2), 602 bytes with no coding history
        var bext: [UInt8] = []
        bext += fixed(info.description, 256)
        bext += fixed(info.originator, 32)
        bext += fixed("", 32)  // originator reference
        let (date, time) = originationStamp(info.originationDate)
        bext += fixed(date, 10) + fixed(time, 8)
        bext += UInt32(truncatingIfNeeded: info.timeReference).littleEndianBytes
        bext += UInt32(truncatingIfNeeded: info.timeReference >> 32).littleEndianBytes
        bext += UInt16(2).littleEndianBytes  // version
        bext += [UInt8](repeating: 0, count: 64 + 10 + 180)  // UMID, loudness, reserved
        precondition(UInt64(bext.count) == bextBodySize)
        out += Array("bext".utf8) + UInt32(bext.count).littleEndianBytes + bext

        let markerRegionOffset = out.count
        out += markerRegion([])!

        out += Array("data".utf8)
        let dataSizeOffset = out.count
        out += UInt32(0).littleEndianBytes
        return (out, dataSizeOffset, markerRegionOffset)
    }

    private static func fixed(_ string: String, _ length: Int) -> [UInt8] {
        var bytes = Array(string.utf8.prefix(length))
        bytes += [UInt8](repeating: 0, count: length - bytes.count)
        return bytes
    }

    private static func originationStamp(_ date: Date) -> (String, String) {
        let c = Calendar(identifier: .gregorian).dateComponents(in: .current, from: date)
        let day = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        let time = String(format: "%02d:%02d:%02d", c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
        return (day, time)
    }
}

extension FixedWidthInteger {
    var littleEndianBytes: [UInt8] {
        withUnsafeBytes(of: littleEndian) { Array($0) }
    }
}

/// What a Take writer needs from a Stem file. `StemWriter` is the real one; tests substitute Stems
/// that fail, to stand in for a Destination that goes away.
public protocol StemSink: AnyObject {
    /// Samples written so far.
    var frameCount: UInt64 { get }
    func append(_ samples: UnsafeBufferPointer<Float>) throws
    func commitHeader() throws
    /// Writes the sizes covering the frames in the file, without flushing, and returns those frames (ShowRecorder #602).
    /// A sink backed by a file must forward it.
    @discardableResult func writeSizes() throws -> UInt64
    /// A handle that syncs the file from another thread, or nil when there is no file to sync (ShowRecorder #602). A sink
    /// backed by a file must forward it.
    func syncHandle() throws -> StemSyncHandle?
    /// Writes the final sizes, flushes and closes.
    func finalize() throws
    /// `finalize` without the flush, for a Stem synced through `syncHandle()` (ShowRecorder #602). A sink backed by a
    /// file must forward it.
    func finalizeWithoutFlush() throws
    @discardableResult func setMarkers(_ markers: [StemMarker]) throws -> Int
}

/// Defaults for a sink with no file, such as a test fake or one that discards. A sink backed by a file (ShowRecorder's
/// `StandInSink`, `StereoPair`'s lanes) must forward `writeSizes()`, `syncHandle()` and `finalizeWithoutFlush()`, or its
/// Stem is never covered or synced.
extension StemSink {
    /// No file: nothing is covered on disk, so 0, and nothing is written.
    @discardableResult public func writeSizes() throws -> UInt64 { frameCount }  // Red stub.
    /// No file: nothing to sync.
    public func syncHandle() throws -> StemSyncHandle? { nil }
    /// No separate non-flushing path: the flushing `finalize`.
    public func finalizeWithoutFlush() throws { try finalize() }
}

/// A named point in a Stem, in samples from the start of the Take.
public struct StemMarker: Equatable, Sendable {
    public var position: UInt32
    public var label: String

    public init(position: UInt32, label: String) {
        self.position = position
        self.label = label
    }
}
