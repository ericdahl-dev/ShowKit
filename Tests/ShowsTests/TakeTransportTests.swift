import Destinations
import Foundation
import Shows
import TakeFile
import Testing

/// Where playback of a Take stands (#1257): position, skips, Marker jumps and solo.
@Suite("Take transport")
struct TakeTransportTests {
    static let rate = 48_000

    static func take(markers: [TakeMetadata.Marker] = [], stems: [(Int, Int)] = [(1, 1), (2, 1), (3, 2)]) -> TakeContents {
        var metadata = TakeMetadata(show: "S", take: 1, startedAt: Date(timeIntervalSince1970: 0), sampleRate: rate,
                                    timeReference: 0, usbChannels: [])
        metadata.markers = markers
        var contents = TakeContents(metadata: metadata, folder: URL(fileURLWithPath: "/nonexistent"), copy: .device,
                                    outcome: .complete)
        contents.stems = stems.map { first, count in
            TakeContents.Stem(file: URL(fileURLWithPath: "/nonexistent/\(first).wav"), name: "Ch \(first)",
                              usbChannels: Array(first ..< first + count))
        }
        return contents
    }

    @Test("Plays and pauses; at the end it stops there, and playing again starts over")
    func playPauseEnd() {
        var transport = TakeTransport(take: Self.take(), lengthFrames: 10 * Self.rate)
        transport.play()
        #expect(transport.isPlaying)
        transport.reached(frame: 4 * Self.rate)
        transport.pause()
        #expect(!transport.isPlaying && transport.seconds == 4)

        transport.play()
        transport.reached(frame: 11 * Self.rate)
        #expect(!transport.isPlaying && transport.position == transport.lengthFrames)
        transport.play()
        #expect(transport.isPlaying && transport.position == 0)
    }

    @Test("An empty Take never plays")
    func emptyTake() {
        var transport = TakeTransport(take: Self.take(), lengthFrames: 0)
        transport.play()
        #expect(!transport.isPlaying)
    }

    @Test("Skips go ten seconds back or forward and stay within the Take")
    func skips() {
        var transport = TakeTransport(take: Self.take(), lengthFrames: 30 * Self.rate)
        transport.skip(seconds: TakeTransport.skipSeconds)
        #expect(transport.seconds == 10)
        transport.skip(seconds: -25)
        #expect(transport.position == 0)
        transport.seek(toFrame: 25 * Self.rate)
        transport.skip(seconds: TakeTransport.skipSeconds)
        #expect(transport.position == transport.lengthFrames)
    }

    @Test("Marker jumps: next goes to the next one or the end; previous skips one just passed, like a CD player")
    func markerJumps() {
        let markers: [TakeMetadata.Marker] = [.init(position: 20 * Self.rate, name: "Song 2", origin: .operator),
                                              .init(position: 5 * Self.rate, name: "Song 1", origin: .operator),
                                              .init(position: 12 * Self.rate, name: "Dropout", origin: .dropout)]
        var transport = TakeTransport(take: Self.take(markers: markers), lengthFrames: 60 * Self.rate)
        #expect(transport.markers.map(\.name) == ["Song 1", "Song 2"])

        transport.nextMarker()
        #expect(transport.seconds == 5)
        transport.nextMarker()
        #expect(transport.seconds == 20)
        transport.nextMarker()
        #expect(transport.position == transport.lengthFrames)

        transport.seek(toFrame: 21 * Self.rate)  // 1 s after Song 2: back past it to Song 1
        transport.previousMarker()
        #expect(transport.seconds == 5)
        transport.seek(toFrame: 30 * Self.rate)  // well after Song 2: back to Song 2
        transport.previousMarker()
        #expect(transport.seconds == 20)
        transport.seek(toFrame: 3 * Self.rate)
        transport.previousMarker()
        #expect(transport.position == 0)
    }

    @Test("Solo hears one Stem, a stereo pair by either channel; soloing it again, or nil, hears them all")
    func solo() {
        var transport = TakeTransport(take: Self.take(), lengthFrames: Self.rate)
        let stems = transport.take.stems
        #expect(stems.allSatisfy { transport.isAudible($0) })

        transport.solo(usbChannel: 4)  // the right side of the stereo pair 3-4
        #expect(transport.soloChannel == 3)
        #expect(stems.map { transport.isAudible($0) } == [false, false, true])

        transport.solo(usbChannel: 3)
        #expect(transport.soloChannel == nil)

        transport.solo(usbChannel: 2)
        transport.solo(usbChannel: 9)  // no Stem: nothing changes
        #expect(transport.soloChannel == 2)
        transport.solo(usbChannel: nil)
        #expect(transport.soloChannel == nil)
    }
}
