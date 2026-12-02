import BroadcastWave
import Destinations
import Foundation
import Shows
import TakeFile
import Testing

/// Opening a Take to play it back: which USB Channels each Stem holds, and which Copy is played (#1282).
@Suite("Take contents")
struct TakeContentsTests {
    let root: URL
    var device: URL { root.appending(path: "Device/S") }
    var drive: URL { root.appending(path: "Drive/S") }
    static let day = Date(timeIntervalSince1970: 1_791_331_200)

    init() {
        root = FileManager.default.temporaryDirectory.appending(path: "TakeContentsTests-\(UUID().uuidString)")
    }

    static func channel(_ number: Int, file: String, name: String, channels: Int? = nil) -> TakeMetadata.USBChannel {
        var channel = TakeMetadata.USBChannel(usbChannel: number, stemFile: file, name: name, hasMixerName: false,
                                              color: .init(hue: "off", inverted: false))
        channel.channels = channels
        return channel
    }

    /// Writes Take `take` into `show` with `channels`, and a short Stem file for each.
    @discardableResult
    func write(_ show: URL, take: Int = 1, _ channels: [TakeMetadata.USBChannel],
               change: (inout TakeMetadata) -> Void = { _ in }) throws -> URL {
        let folder = show.appending(path: TakeMetadata.name(take: take), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var metadata = TakeMetadata(show: "S", take: take, startedAt: Self.day, sampleRate: 48_000, timeReference: 0,
                                    usbChannels: channels)
        change(&metadata)
        try metadata.write(to: folder)
        for channel in channels {
            let stem = try StemWriter.open(
                url: folder.appending(path: channel.stemFile),
                info: .init(sampleRate: 48_000, description: channel.name, originator: "ShowRecorder", timeReference: 0,
                            originationDate: Self.day),
                resumingAt: nil)
            try [Float](repeating: 0, count: 480 * channel.channelCount).withUnsafeBufferPointer { try stem.append($0) }
            try stem.finalize()
        }
        return folder
    }

    @Test("Each mono Stem holds its own USB Channel, in channel order")
    func mono() throws {
        try write(device, [Self.channel(2, file: "02 Bass.wav", name: "Bass"), Self.channel(1, file: "01 Kick.wav", name: "Kick")])

        let take = try #require(ShowList.takes(deviceShow: device, driveShow: nil).first)
        #expect(take.stems.map(\.usbChannels) == [[1], [2]])
        #expect(take.stems.map(\.name) == ["Kick", "Bass"])
        #expect(take.stem(forUSBChannel: 2)?.file.lastPathComponent == "02 Bass.wav")
        #expect(take.copy == .device && take.sampleRate == 48_000 && take.silentUSBChannels.isEmpty)
    }

    @Test("A stereo Stem holds both channels of its pair (#1088)")
    func stereo() throws {
        try write(device, [Self.channel(1, file: "Stereo.wav", name: "Stereo", channels: 2)])

        let take = try #require(ShowList.takes(deviceShow: device, driveShow: nil).first)
        #expect(take.stems.map(\.usbChannels) == [[1, 2]])
        #expect(take.stem(forUSBChannel: 2)?.name == "Stereo")
    }

    @Test("A channel not armed, or whose Stem file is gone, has no Stem and plays silence")
    func silentChannels() throws {
        let folder = try write(device, [Self.channel(1, file: "01 A.wav", name: "A"), Self.channel(3, file: "03 C.wav", name: "C"),
                                        Self.channel(4, file: "04 D.wav", name: "D")])
        try FileManager.default.removeItem(at: folder.appending(path: "03 C.wav"))

        let take = try #require(ShowList.takes(deviceShow: device, driveShow: nil).first)
        #expect(take.stems.map(\.usbChannels) == [[1], [4]])
        #expect(take.silentUSBChannels == [2, 3])
        #expect(take.stem(forUSBChannel: 2) == nil)
    }

    @Test("The Copy with no Gaps is played; the Device's when both are complete")
    func copyChoice() throws {
        let channels = [Self.channel(1, file: "01 A.wav", name: "A")]
        try write(device, take: 1, channels)
        try write(drive, take: 1, channels)
        try write(device, take: 2, channels) { $0.gaps = [.init(copy: .device, start: 0, end: 10)] }
        try write(drive, take: 2, channels) { $0.gaps = [.init(copy: .device, start: 0, end: 10)] }

        let takes = ShowList.takes(deviceShow: device, driveShow: drive)
        #expect(takes.map(\.metadata.take) == [1, 2])
        #expect(takes.map(\.copy) == [.device, .drive])
        #expect(takes.map(\.outcome) == [.complete, .complete])
    }

    @Test("A Take with Gaps in both Copies is still played, and says so")
    func gapsInBoth() throws {
        let channels = [Self.channel(1, file: "01 A.wav", name: "A")]
        let gaps: [TakeMetadata.Gap] = [.init(copy: .device, start: 0, end: 10), .init(copy: .drive, start: 20, end: 30)]
        try write(device, channels) { $0.gaps = gaps }
        try write(drive, channels) { $0.gaps = gaps }

        let take = try #require(ShowList.takes(deviceShow: device, driveShow: drive).first)
        #expect(take.copy == .device && take.outcome == .hasGaps)
    }

    @Test("A Drive only Take the Device holds as stand-ins is played from the Drive; a Show only on the Drive plays from it")
    func driveOnly() throws {
        let channels = [Self.channel(1, file: "01 A.wav", name: "A")]
        try write(device, take: 1, channels) { $0.standIns = [.init(start: 0, end: 4_800)] }
        try write(drive, take: 1, channels)
        try write(drive, take: 2, channels)

        let takes = ShowList.takes(deviceShow: device, driveShow: drive)
        #expect(takes.map(\.copy) == [.drive, .drive])
        #expect(ShowList.takes(deviceShow: root.appending(path: "Device/Missing"), driveShow: drive).count == 2)
    }

    @Test("Markers are the operator's, in the order placed")
    func markers() throws {
        try write(device, [Self.channel(1, file: "01 A.wav", name: "A")]) {
            $0.markers = [.init(position: 4_800, name: "Song 1", origin: .operator), .init(position: 100, name: "Dropout", origin: .dropout),
                          .init(position: 9_600, name: "Song 2", origin: .operator)]
        }

        let take = try #require(ShowList.takes(deviceShow: device, driveShow: nil).first)
        #expect(take.markers.map(\.name) == ["Song 1", "Song 2"])
    }
}
