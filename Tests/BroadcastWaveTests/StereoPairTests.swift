@testable import BroadcastWave
import Foundation
import Testing

/// A stereo pair's two lanes (#1088): the Take writer feeds them like two mono Stems, one USB Channel each, and they write
/// one interleaved stereo Stem. Built around a pair so a mixer whose USB sends are all pairs (Pioneer DJM, #364) can reuse it.
@Suite("Stereo pair lanes")
struct StereoPairTests {
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "StereoPairTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    static let info = StereoStemTests.info

    static func left(_ range: Range<Int>) -> [Float] { range.map { Float($0 % 100_000) / 8_388_608 } }
    static func right(_ range: Range<Int>) -> [Float] { range.map { -Float($0 % 100_000) / 8_388_608 } }

    func makeLanes(_ name: String) throws -> (url: URL, left: any StemSink, right: any StemSink) {
        let url = folder.appending(path: name)
        let lanes = StereoPair.lanes(writingTo: try StemWriter(url: url, info: Self.info))
        return (url, lanes.left, lanes.right)
    }

    @Test("Blocks fed left then right, as the Take writer drains its ring, become one interleaved stereo Stem")
    func interleaves() throws {
        let (url, left, right) = try makeLanes("pair.wav")
        for start in stride(from: 0, to: 10_000, by: 4_096) {
            let block = start..<min(start + 4_096, 10_000)
            try Self.left(block).withUnsafeBufferPointer { try left.append($0) }
            try Self.right(block).withUnsafeBufferPointer { try right.append($0) }
            try left.commitHeader()
            try right.commitHeader()
        }
        #expect(left.frameCount == 10_000)
        #expect(right.frameCount == 10_000)
        try left.finalize()
        try right.finalize()
        let stem = try StemFile.inspect(url)
        #expect(stem.channelCount == 2)
        #expect(stem.frameCount == 10_000)
        #expect(try StemWriter.readSamples(url: url, frames: 0..<10_000) == StereoStemTests.frames(0..<10_000))
    }

    @Test("A lane fed ahead of the other waits for it: each lane counts what it was given, the file only whole frames")
    func laneAhead() throws {
        let (url, left, right) = try makeLanes("ahead.wav")
        try Self.left(0..<3_000).withUnsafeBufferPointer { try left.append($0) }
        #expect(left.frameCount == 3_000)
        #expect(right.frameCount == 0)
        try Self.right(0..<1_000).withUnsafeBufferPointer { try right.append($0) }
        #expect(left.frameCount == 3_000)
        #expect(right.frameCount == 1_000)
        try Self.right(1_000..<3_000).withUnsafeBufferPointer { try right.append($0) }
        try left.finalize()
        try right.finalize()
        #expect(try StemWriter.readSamples(url: url, frames: 0..<3_000) == StereoStemTests.frames(0..<3_000))
    }

    @Test("A pair finalized with one lane ahead loses none of its audio: the other channel is silence there")
    func finalizeUneven() throws {
        let (url, left, right) = try makeLanes("uneven.wav")
        try Self.left(0..<2_000).withUnsafeBufferPointer { try left.append($0) }
        try Self.right(0..<1_500).withUnsafeBufferPointer { try right.append($0) }
        try left.finalize()
        try right.finalize()  // a second finalize, from the other lane, does nothing
        #expect(try StemFile.inspect(url).frameCount == 2_000)
        let samples = try StemWriter.readSamples(url: url, frames: 1_500..<2_000)
        #expect(stride(from: 0, to: samples.count, by: 2).map { samples[$0] } == Self.left(1_500..<2_000))
        #expect(stride(from: 1, to: samples.count, by: 2).allSatisfy { samples[$0] == 0 })
    }

    @Test("Markers set through either lane are written once into the stereo Stem")
    func markers() throws {
        let (url, left, right) = try makeLanes("marked.wav")
        try Self.left(0..<1_000).withUnsafeBufferPointer { try left.append($0) }
        try Self.right(0..<1_000).withUnsafeBufferPointer { try right.append($0) }
        let markers = [StemMarker(position: 500, label: "Chorus")]
        #expect(try left.setMarkers(markers) == 1)
        #expect(try right.setMarkers(markers) == 1)
        try left.finalize()
        try right.finalize()
        let data = try Data(contentsOf: url)
        #expect(data.ranges(of: Data("Chorus".utf8)).count == 1)
    }

    @Test("Lanes on a resumed stereo Stem (a Drive that came back) carry on after its frames")
    func resumed() throws {
        let url = folder.appending(path: "resumed.wav")
        let first = StereoPair.lanes(writingTo: try StemWriter(url: url, info: Self.info))
        try Self.left(0..<1_000).withUnsafeBufferPointer { try first.left.append($0) }
        try Self.right(0..<1_000).withUnsafeBufferPointer { try first.right.append($0) }
        try first.left.commitHeader()
        try first.left.finalize()

        let again = StereoPair.lanes(writingTo: try StemWriter.open(url: url, info: Self.info, resumingAt: 1_000))
        #expect(again.left.frameCount == 1_000)
        #expect(again.right.frameCount == 1_000)
        try Self.left(1_000..<2_000).withUnsafeBufferPointer { try again.left.append($0) }
        try Self.right(1_000..<2_000).withUnsafeBufferPointer { try again.right.append($0) }
        try again.right.finalize()
        try again.left.finalize()
        #expect(try StemWriter.readSamples(url: url, frames: 0..<2_000) == StereoStemTests.frames(0..<2_000))
    }

    // MARK: - Lane counts (#131)

    static let rates = [44_100, 48_000, 88_200, 96_000]

    static func info(rate: Int) -> StemWriter.Info {
        StemWriter.Info(sampleRate: rate, description: "Stereo", originator: "ShowRecorder", timeReference: 0, originationDate: .now, channels: 2)
    }

    @Test("Each lane counts the frames it was given, on a new Stem and a resumed one, and both count the whole file once finalized", arguments: rates)
    func laneCounts(rate: Int) throws {
        let url = folder.appending(path: "counts-\(rate).wav")
        let block = rate / 10
        let audio = Self.left(0..<block)
        let first = StereoPair.lanes(writingTo: try StemWriter(url: url, info: Self.info(rate: rate)))
        #expect([first.left.frameCount, first.right.frameCount] == [0, 0])
        try audio.withUnsafeBufferPointer { try first.left.append($0) }
        #expect([first.left.frameCount, first.right.frameCount] == [UInt64(block), 0])
        try audio.withUnsafeBufferPointer { try first.right.append($0) }
        #expect([first.left.frameCount, first.right.frameCount] == [UInt64(block), UInt64(block)])
        try first.left.finalize()

        let again = StereoPair.lanes(writingTo: try StemWriter.open(url: url, info: Self.info(rate: rate), resumingAt: UInt64(block)))
        #expect([again.left.frameCount, again.right.frameCount] == [UInt64(block), UInt64(block)])
        try audio.withUnsafeBufferPointer { try again.right.append($0) }
        #expect([again.left.frameCount, again.right.frameCount] == [UInt64(block), UInt64(2 * block)])
        try again.left.finalize()  // the lane behind asks: it is filled with silence
        #expect([again.left.frameCount, again.right.frameCount] == [UInt64(2 * block), UInt64(2 * block)])
        try again.right.finalize()
        #expect([again.left.frameCount, again.right.frameCount] == [UInt64(2 * block), UInt64(2 * block)])
        #expect(try StemFile.inspect(url).frameCount == UInt64(2 * block))
    }

    @Test("Frames a failed write lost are not counted in either lane")
    func failedWriteNotCounted() throws {
        final class Failing: StemSink {
            var frameCount: UInt64 = 1_000
            func append(_ samples: UnsafeBufferPointer<Float>) throws { throw CocoaError(.fileWriteUnknown) }
            func commitHeader() throws {}
            func finalize() throws {}
            func setMarkers(_ markers: [StemMarker]) throws -> Int { 0 }
        }
        let lanes = StereoPair.lanes(writingTo: Failing())
        try Self.left(0..<300).withUnsafeBufferPointer { try lanes.left.append($0) }
        #expect(throws: CocoaError.self) { try Self.right(0..<200).withUnsafeBufferPointer { try lanes.right.append($0) } }
        #expect([lanes.left.frameCount, lanes.right.frameCount] == [1_100, 1_000])
        #expect(throws: CocoaError.self) { try lanes.right.finalize() }
        #expect([lanes.left.frameCount, lanes.right.frameCount] == [1_000, 1_000])
    }

    @Test("After a failed write, finalize drops what the lane ahead still held: the file ends at its last good frame", arguments: rates)
    func finalizeAfterFailedWrite(rate: Int) throws {
        final class FailsOnce: StemSink {
            let stem: StemWriter
            var failNext = false
            init(_ stem: StemWriter) { self.stem = stem }
            var frameCount: UInt64 { stem.frameCount }
            func append(_ samples: UnsafeBufferPointer<Float>) throws {
                if failNext {
                    failNext = false
                    throw CocoaError(.fileWriteUnknown)
                }
                try stem.append(samples)
            }
            func commitHeader() throws { try stem.commitHeader() }
            func finalize() throws { try stem.finalize() }
            func setMarkers(_ markers: [StemMarker]) throws -> Int { try stem.setMarkers(markers) }
        }
        let url = folder.appending(path: "failed-\(rate).wav")
        let block = rate / 100
        let file = FailsOnce(try StemWriter(url: url, info: Self.info(rate: rate)))
        let lanes = StereoPair.lanes(writingTo: file)
        try Self.left(0..<2 * block).withUnsafeBufferPointer { try lanes.left.append($0) }
        try Self.right(0..<block).withUnsafeBufferPointer { try lanes.right.append($0) }
        try Self.left(2 * block..<3 * block).withUnsafeBufferPointer { try lanes.left.append($0) }
        file.failNext = true
        #expect(throws: CocoaError.self) {
            try Self.right(block..<2 * block).withUnsafeBufferPointer { try lanes.right.append($0) }
        }
        try lanes.left.finalize()
        try lanes.right.finalize()
        let frames = try StemFile.inspect(url).frameCount
        #expect(frames == UInt64(block))
        #expect(try StemWriter.readSamples(url: url, frames: 0..<Int(frames)) == StereoStemTests.frames(0..<block))
        #expect([lanes.left.frameCount, lanes.right.frameCount] == [frames, frames])
    }

    /// Run it with `swift test -c release --sanitize=thread` to see a race itself; a normal run checks the counts the reader sees.
    @Test("Another thread can read a lane's count while the writer appends, and never sees it go down", arguments: rates)
    func countReadWhileAppending(rate: Int) throws {
        let lanes = StereoPair.lanes(writingTo: try StemWriter(url: folder.appending(path: "race-\(rate).wav"), info: Self.info(rate: rate)))
        nonisolated(unsafe) let left = lanes.left
        nonisolated(unsafe) var wentDown = 0
        let started = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            started.signal()
            var last: UInt64 = 0
            for _ in 0..<200_000 {
                let count = left.frameCount
                if count < last { wentDown += 1 }
                last = count
            }
            finished.signal()
        }
        try #require(started.wait(timeout: .now() + 10) == .success)
        let block = Self.left(0..<rate / 100)
        for _ in 0..<200 {
            try block.withUnsafeBufferPointer { try lanes.left.append($0) }
            try block.withUnsafeBufferPointer { try lanes.right.append($0) }
        }
        try #require(finished.wait(timeout: .now() + 60) == .success)
        #expect(wentDown == 0)
        #expect(lanes.left.frameCount == UInt64(200 * (rate / 100)))
        try lanes.left.finalize()
    }
}
