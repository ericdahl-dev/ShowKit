import Foundation

/// Repair for one Stem (#14): fills stretches of a Copy's Stem from the same Stem in the other Copy.
public enum StemRepair {
    /// A fill asked to stop before it finished.
    public struct Stopped: Error {
        public init() {}
    }

    /// Copies `ranges` (in frames) from `source` into `target`, and extends `target` to `length` frames
    /// from `source` if it ended early. Frames `source` doesn't have are left as they are in `ranges`, and written as silence past the end of `target`. Then writes
    /// `markers`, finalizes `target` and syncs it to the disk, so the two Stems end byte-identical.
    /// - Parameter syncCalls: how the final sync reaches the disk; tests swap it.
    /// - Parameter sourceStart: the Take frame `source`'s first frame is: 0 for a Copy, where a Drive only Take's
    ///   Device stand-in began for one (#196). Frames are always Take frames.
    /// - Parameter shouldStop: asked before each piece; when it says to stop, this throws `Stopped`, leaving `target`
    ///   with what was written so far and its header as it was.
    public static func fill(
        target: URL, from source: URL, sourceStart: Int = 0, ranges: [Range<Int>], length: Int, markers: [StemMarker],
        shouldStop: () -> Bool = { false }, syncCalls: StemSyncCalls = .system
    ) throws {
        func read(_ part: Range<Int>) throws -> [Float] {
            try StemWriter.readSamples(url: source, frames: (part.lowerBound - sourceStart)..<(part.upperBound - sourceStart))
        }
        let targetFile = try StemFile.inspect(target)
        let targetFrames = targetFile.framesOnDisk
        // Only frames the source really holds: `readSamples` answers silence past its end, and silence written over audio the
        // target has (an uncommitted tail that did reach the disk, say) would destroy it (#602).
        // Looked at only when something will be read from it: a stand-in with nothing to give may be missing altogether.
        let needsSource = !ranges.isEmpty || Int(targetFrames) < length
        let sourceFile = needsSource ? try StemFile.inspect(source) : nil
        // A stereo Stem is never filled from a mono one, or the other way round (#1088): its frames would be scrambled.
        if let sourceFile, sourceFile.channelCount != targetFile.channelCount {
            throw CocoaError(.fileReadCorruptFile, userInfo: [
                NSFilePathErrorKey: source.path, NSLocalizedDescriptionKey: "\(source.lastPathComponent) doesn't have the same channels as the Stem it would repair."])
        }
        let sourceEnd = sourceStart + Int(sourceFile?.framesOnDisk ?? 0)
        let writer = try StemWriter.reopen(url: target)
        writer.syncCalls = syncCalls
        let chunk = 48_000

        for range in ranges {
            var start = max(range.lowerBound, sourceStart)
            let end = min(range.upperBound, Int(targetFrames), sourceEnd)
            while start < end {
                if shouldStop() { throw Stopped() }
                let part = start..<min(start + chunk, end)
                try read(part).withUnsafeBufferPointer { try writer.overwrite($0, atFrame: UInt64(part.lowerBound)) }
                start = part.upperBound
            }
        }
        var next = Int(targetFrames)
        while next < length {
            if shouldStop() { throw Stopped() }
            let part = next..<min(next + chunk, length)
            try read(part).withUnsafeBufferPointer { try writer.append($0) }
            next = part.upperBound
        }
        try writer.setMarkers(markers)
        // Synced after the final sizes and before the fill counts as done: `finalize` doesn't flush (ShowRecorder #602).
        let sync = try writer.syncHandle()
        defer { sync?.close() }
        try writer.finalize()
        try sync?.sync(.plain)
    }
}
