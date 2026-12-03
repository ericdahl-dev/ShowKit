import Destinations
import Foundation
import Shows
import TakeFile
import Testing

/// Where a jump or a skip lands (#30): the rules ShowRecorder's TakeTransport and SoundcheckPlayer's PlaybackController
/// each wrote, in one place. Positions are in Take frames.
@Suite("Position rules")
struct PositionRulesTests {
    /// The rates the apps record and play at.
    static let rates: [Double] = [44_100, 48_000, 88_200, 96_000]

    /// One row: Markers and the position in seconds, and where each move lands, in seconds.
    struct Row: CustomTestStringConvertible, Sendable {
        let label: String
        var length: Double = 60
        let markers: [Double]
        let at: Double
        let next: Double
        let previous: Double
        let forward: Double
        let back: Double
        var testDescription: String { label }
    }

    static let rows: [Row] = [
        // No Markers: the Marker jumps go to the ends, and forward and back skip 10 s.
        Row(label: "no Markers, mid-Take", markers: [], at: 30, next: 60, previous: 0, forward: 40, back: 20),
        Row(label: "no Markers, near the start", markers: [], at: 5, next: 60, previous: 0, forward: 15, back: 0),
        Row(label: "no Markers, near the end", markers: [], at: 55, next: 60, previous: 0, forward: 60, back: 45),
        Row(label: "no Markers, past the length", markers: [], at: 70, next: 60, previous: 0, forward: 60, back: 50),
        Row(label: "no Markers, before the start", markers: [], at: -3, next: 60, previous: 0, forward: 10, back: 0),

        // One Marker.
        Row(label: "one Marker, before it", markers: [20], at: 10, next: 20, previous: 0, forward: 20, back: 0),
        Row(label: "one Marker, at it", markers: [20], at: 20, next: 60, previous: 0, forward: 60, back: 0),
        Row(label: "one Marker, 1 s after: within the grace", markers: [20], at: 21, next: 60, previous: 0,
            forward: 60, back: 0),
        Row(label: "one Marker, exactly 2 s after: still within", markers: [20], at: 22, next: 60, previous: 0,
            forward: 60, back: 0),
        Row(label: "one Marker, 3 s after: back to it", markers: [20], at: 23, next: 60, previous: 20,
            forward: 60, back: 20),

        // Two Markers, given out of order.
        Row(label: "two Markers, at the start", markers: [20, 5], at: 0, next: 5, previous: 0, forward: 5, back: 0),
        Row(label: "two Markers, near the start", markers: [20, 5], at: 1, next: 5, previous: 0, forward: 5, back: 0),
        Row(label: "two Markers, at the first", markers: [20, 5], at: 5, next: 20, previous: 0, forward: 20, back: 0),
        Row(label: "two Markers, just after the second", markers: [20, 5], at: 21, next: 60, previous: 5,
            forward: 60, back: 5),
        Row(label: "two Markers, well after the second", markers: [20, 5], at: 30, next: 60, previous: 20,
            forward: 60, back: 20),
        Row(label: "two Markers, near the end", markers: [20, 5], at: 59, next: 60, previous: 20, forward: 60,
            back: 20),
        Row(label: "two Markers, past the length", markers: [20, 5], at: 70, next: 60, previous: 20, forward: 60,
            back: 20),

        // Markers at the edges.
        Row(label: "a Marker at 0", markers: [0, 20], at: 3, next: 20, previous: 0, forward: 20, back: 0),
        Row(label: "a Marker past the length lands on the end", markers: [20, 80], at: 30, next: 60, previous: 20,
            forward: 60, back: 20),

        // A zero-length Take: everything lands on 0.
        Row(label: "zero length, no Markers", length: 0, markers: [], at: 0, next: 0, previous: 0, forward: 0, back: 0),
        Row(label: "zero length, past it", length: 0, markers: [], at: 5, next: 0, previous: 0, forward: 0, back: 0),
        Row(label: "zero length, a Marker", length: 0, markers: [0], at: 0, next: 0, previous: 0, forward: 0, back: 0),
    ]

    @Test("Next and previous Marker, and forward and back (a Marker, or 10 s with none)", arguments: rows, rates)
    func moves(row: Row, rate: Double) {
        func frames(_ seconds: Double) -> Int { Int(seconds * rate) }
        let rules = PositionRules(lengthFrames: frames(row.length), sampleRate: rate, markers: row.markers.map(frames))
        let at = frames(row.at)
        #expect(rules.nextMarker(from: at) == frames(row.next), "next")
        #expect(rules.previousMarker(from: at) == frames(row.previous), "previous")
        #expect(rules.forward(from: at) == frames(row.forward), "forward")
        #expect(rules.back(from: at) == frames(row.back), "back")
    }

    @Test("Markers are kept in Take order; forward and back skip only when there are none")
    func markersAndSkips() {
        #expect(PositionRules(lengthFrames: 100, sampleRate: 48_000, markers: [30, 10, 20]).markers == [10, 20, 30])
        #expect(PositionRules(lengthFrames: 100, sampleRate: 48_000).skipsInsteadOfMarkers)
        #expect(!PositionRules(lengthFrames: 100, sampleRate: 48_000, markers: [10]).skipsInsteadOfMarkers)
    }

    /// One skip row: from a position, by some seconds, to where it lands (all in seconds).
    struct SkipRow: CustomTestStringConvertible, Sendable {
        let label: String
        let at: Double
        let by: Double
        let to: Double
        var testDescription: String { label }
    }

    static let skipRows: [SkipRow] = [
        SkipRow(label: "forward 10 s", at: 30, by: 10, to: 40),
        SkipRow(label: "back 10 s", at: 30, by: -10, to: 20),
        SkipRow(label: "back from near the start stops at 0", at: 4, by: -10, to: 0),
        SkipRow(label: "forward from near the end stops at the end", at: 56, by: 10, to: 60),
        SkipRow(label: "from past the length, back from the end", at: 75, by: -10, to: 50),
        SkipRow(label: "half a second", at: 30, by: 0.5, to: 30.5),
        SkipRow(label: "nothing", at: 30, by: 0, to: 30),
    ]

    @Test("A skip counts seconds at the Take's own rate and stays within the Take", arguments: skipRows, rates)
    func skips(row: SkipRow, rate: Double) {
        let rules = PositionRules(lengthFrames: Int(60 * rate), sampleRate: rate)
        #expect(rules.skipped(from: Int(row.at * rate), seconds: row.by) == Int(row.to * rate))
    }

    @Test("A skip of 10 s is 441 000 frames at 44.1 kHz and 960 000 at 96 kHz")
    func skipFrames() {
        #expect(PositionRules(lengthFrames: 10_000_000, sampleRate: 44_100).skipped(from: 0, seconds: 10) == 441_000)
        #expect(PositionRules(lengthFrames: 10_000_000, sampleRate: 96_000).skipped(from: 0, seconds: 10) == 960_000)
        #expect(PositionRules.skipSeconds == 10)
        #expect(PositionRules.previousMarkerGrace == 2)
    }

    @Test("Clamping keeps any frame within 0 and the length, which is never below 0")
    func clamping() {
        let rules = PositionRules(lengthFrames: 1_000, sampleRate: 48_000)
        #expect(rules.clamped(-1) == 0)
        #expect(rules.clamped(500) == 500)
        #expect(rules.clamped(1_000) == 1_000)
        #expect(rules.clamped(1_001) == 1_000)
        #expect(rules.clamped(.max) == 1_000)
        #expect(rules.clamped(.min) == 0)

        let negative = PositionRules(lengthFrames: -10, sampleRate: 48_000, markers: [5])
        #expect(negative.lengthFrames == 0)
        #expect(negative.clamped(5) == 0)
        #expect(negative.nextMarker(from: 0) == 0)
    }

    @Test("Extreme input never traps: huge skips, extreme positions, a rate of 0 or not a number")
    func extremes() {
        let rules = PositionRules(lengthFrames: 480_000, sampleRate: 48_000, markers: [240_000])
        #expect(rules.skipped(from: 0, seconds: .infinity) == 480_000)
        #expect(rules.skipped(from: 0, seconds: -.infinity) == 0)
        #expect(rules.skipped(from: 100, seconds: .nan) == 100)
        #expect(rules.skipped(from: .max, seconds: 1e300) == 480_000)
        #expect(rules.previousMarker(from: .max) == 240_000)
        #expect(rules.previousMarker(from: .min) == 0)
        #expect(rules.nextMarker(from: .min) == 240_000)

        // A rate that isn't positive counts as 1 Hz, as TakeTransport does: a frame a second.
        for rate in [0, -48_000, Double.nan] {
            let odd = PositionRules(lengthFrames: 100, sampleRate: rate)
            #expect(odd.sampleRate == 1)
            #expect(odd.skipped(from: 50, seconds: 10) == 60)
        }
    }

    /// One Play row: the length and the position in seconds, and where Play starts, in seconds.
    struct PlayRow: CustomTestStringConvertible, Sendable {
        let label: String
        var length: Double = 60
        let at: Double
        let starts: Double
        var testDescription: String { label }
    }

    static let playRows: [PlayRow] = [
        PlayRow(label: "at the start", at: 0, starts: 0),
        PlayRow(label: "mid-Take: where it is", at: 30, starts: 30),
        PlayRow(label: "near the end: where it is", at: 59.5, starts: 59.5),
        PlayRow(label: "at the end: over from 0", at: 60, starts: 0),
        PlayRow(label: "past the length: over from 0", at: 70, starts: 0),
        PlayRow(label: "before the start: from 0", at: -3, starts: 0),
        PlayRow(label: "zero length", length: 0, at: 0, starts: 0),
        PlayRow(label: "zero length, past it", length: 0, at: 5, starts: 0),
    ]

    @Test("Play starts where the position is, or over from 0 at or past the end", arguments: playRows, rates)
    func playStart(row: PlayRow, rate: Double) {
        func frames(_ seconds: Double) -> Int { Int(seconds * rate) }
        let rules = PositionRules(lengthFrames: frames(row.length), sampleRate: rate, markers: [frames(20)])
        #expect(rules.playStart(from: frames(row.at)) == frames(row.starts))
    }

    @Test("Play one frame before the end plays on from there")
    func playStartLastFrame() {
        let rules = PositionRules(lengthFrames: 1_000, sampleRate: 48_000)
        #expect(rules.playStart(from: 999) == 999)
        #expect(rules.playStart(from: .max) == 0)
        #expect(rules.playStart(from: .min) == 0)
    }

    @Test("From a ShowRecorder Take: its rate and its operator's Markers only")
    func fromTake() {
        var metadata = TakeMetadata(show: "S", take: 1, startedAt: Date(timeIntervalSince1970: 0), sampleRate: 44_100,
                                    timeReference: 0, usbChannels: [])
        metadata.markers = [.init(position: 20 * 44_100, name: "Song 2", origin: .operator),
                            .init(position: 5 * 44_100, name: "Song 1", origin: .operator),
                            .init(position: 12 * 44_100, name: "Dropout", origin: .dropout)]
        let take = TakeContents(metadata: metadata, folder: URL(fileURLWithPath: "/nonexistent"), copy: .device,
                                outcome: .complete)
        let rules = PositionRules(take: take, lengthFrames: 60 * 44_100)
        #expect(rules.sampleRate == 44_100)
        #expect(rules.lengthFrames == 60 * 44_100)
        #expect(rules.markers == [5 * 44_100, 20 * 44_100])
    }
}
