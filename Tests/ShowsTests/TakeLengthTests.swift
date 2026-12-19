import BroadcastWave
import Destinations
import Foundation
import Shows
import TakeFile
import Testing

/// A Take's length in frames, read from its Stem files (#56, step a): what `TakeTransport.open` measured, now public on
/// its own so each app's transport can ask for it.
@Suite("Take length")
struct TakeLengthTests {
    static let rates = [44_100, 48_000, 88_200, 96_000]
    static let day = Date(timeIntervalSince1970: 1_791_331_200)

    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "TakeLengthTests-\(UUID().uuidString)",
                                                                  directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Writes a Stem of `frames` frames (each `channels` samples) at `rate` and returns its file.
    func stem(_ name: String, frames: Int, rate: Int, channels: Int = 1) throws -> URL {
        let url = folder.appending(path: name)
        let writer = try StemWriter.open(
            url: url,
            info: .init(sampleRate: rate, description: name, originator: "ShowRecorder", timeReference: 0,
                        originationDate: Self.day, channels: channels),
            resumingAt: nil)
        try [Float](repeating: 0.25, count: frames * channels).withUnsafeBufferPointer { try writer.append($0) }
        try writer.finalize()
        return url
    }

    /// A Take at `rate` holding `files` as its Stems, from USB Channel 1 up, whether or not each file is there.
    static func take(rate: Int, _ files: [(url: URL, channels: Int)], markers: [Int] = []) -> TakeContents {
        var metadata = TakeMetadata(show: "S", take: 1, startedAt: day, sampleRate: rate, timeReference: 0, usbChannels: [])
        metadata.markers = markers.map { .init(position: $0, name: "M\($0)", origin: .operator) }
        var contents = TakeContents(metadata: metadata, folder: URL(fileURLWithPath: "/nonexistent"), copy: .device,
                                    outcome: .complete)
        var next = 1
        contents.stems = files.map { file in
            defer { next += file.channels }
            return TakeContents.Stem(file: file.url, name: file.url.lastPathComponent,
                                     usbChannels: Array(next ..< next + file.channels))
        }
        return contents
    }

    @Test("A Take is as long as its longest Stem", arguments: rates)
    func longestStem(rate: Int) throws {
        let take = Self.take(rate: rate, [(try stem("1.wav", frames: rate, rate: rate), 1),
                                          (try stem("2.wav", frames: rate * 5 / 2, rate: rate), 1),
                                          (try stem("3.wav", frames: rate / 2, rate: rate), 1)])
        #expect(take.lengthFrames() == rate * 5 / 2)
    }

    @Test("A stereo Stem counts frames, not samples (#1088)", arguments: rates)
    func stereoStem(rate: Int) throws {
        let take = Self.take(rate: rate, [(try stem("Pair.wav", frames: rate * 3, rate: rate, channels: 2), 2),
                                          (try stem("Mono.wav", frames: rate, rate: rate), 1)])
        #expect(take.lengthFrames() == rate * 3)
    }

    @Test("A missing or unreadable Stem counts as empty; the others still give the length", arguments: rates)
    func missingAndUnreadable(rate: Int) throws {
        let garbage = folder.appending(path: "Garbage.wav")
        try Data("not a wave file".utf8).write(to: garbage)
        let take = Self.take(rate: rate, [(folder.appending(path: "Gone.wav"), 1),
                                          (garbage, 1),
                                          (try stem("Kick.wav", frames: rate * 2, rate: rate), 1)])
        #expect(take.lengthFrames() == rate * 2)
    }

    @Test("A Take with no Stems, or none that can be read, is 0 frames long")
    func emptyTake() throws {
        let garbage = folder.appending(path: "Garbage.wav")
        try Data().write(to: garbage)
        #expect(Self.take(rate: 48_000, []).lengthFrames() == 0)
        #expect(Self.take(rate: 48_000, [(folder.appending(path: "Gone.wav"), 1), (garbage, 1)]).lengthFrames() == 0)
    }

    @Test("A Stem cut off before its header caught up counts what the header declares, like StemFile.frameCount")
    func headerLags() throws {
        let rate = 48_000
        let url = try stem("Cut.wav", frames: rate, rate: rate)
        let declared = try StemFile.inspect(url).frameCount
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(repeating: 0, count: 3 * 100))  // 100 more frames the header doesn't declare
        try handle.close()
        #expect(Self.take(rate: rate, [(url, 1)]).lengthFrames() == Int(declared))
    }

    @Test("TakeTransport.open measures the same length", arguments: rates)
    func transportAgrees(rate: Int) throws {
        let take = Self.take(rate: rate, [(try stem("1.wav", frames: rate / 4, rate: rate), 1),
                                          (try stem("2.wav", frames: rate * 3 / 2, rate: rate), 1),
                                          (folder.appending(path: "Gone.wav"), 1)])
        #expect(TakeTransport.open(take).lengthFrames == take.lengthFrames())
        #expect(TakeTransport.open(take).lengthFrames == rate * 3 / 2)
        #expect(TakeTransport.open(Self.take(rate: rate, [])).lengthFrames == 0)
    }

    @Test("PositionRules for a Take reads its length, rate and Markers", arguments: rates)
    func positionRules(rate: Int) throws {
        let take = Self.take(rate: rate, [(try stem("1.wav", frames: rate * 4, rate: rate), 1)], markers: [rate * 3, rate])
        let rules = PositionRules(take: take)
        #expect(rules == PositionRules(lengthFrames: rate * 4, sampleRate: Double(rate), markers: [rate, rate * 3]))
        #expect(rules == PositionRules(take: take, lengthFrames: take.lengthFrames()))
    }
}
