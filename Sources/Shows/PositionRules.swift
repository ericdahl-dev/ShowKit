/// Where a jump or a skip lands while playing a Take or a Folder of Stems (#30): next and previous Marker, the 10 s skip
/// when there are no Markers, where Play starts, and clamping to the length. Positions are in Take frames, counted at `sampleRate`.
///
/// Pure, so both apps call the same rules: each keeps its own transport for threading and audio. No Apple frameworks,
/// so it runs on Linux too.
public struct PositionRules: Equatable, Sendable {
    /// How far one skip back or forward goes.
    public static let skipSeconds: Double = 10
    /// Jumping to the previous Marker within this long after one goes to the one before it, as on a CD player.
    public static let previousMarkerGrace: Double = 2

    /// The length in frames; never below 0.
    public let lengthFrames: Int
    /// The rate frames are counted at: the Take's own. A rate that isn't positive counts as 1.
    public let sampleRate: Double
    /// The Markers' positions in Take order. A Folder of Stems has none.
    public let markers: [Int]

    public init(lengthFrames: Int, sampleRate: Double, markers: [Int] = []) {
        self.lengthFrames = max(lengthFrames, 0)
        self.sampleRate = sampleRate > 0 && sampleRate.isFinite ? sampleRate : 1
        self.markers = markers.sorted()
    }

    /// With no Markers, the jump buttons skip 10 s back and forward instead (SoundcheckPlayer #68).
    public var skipsInsteadOfMarkers: Bool { markers.isEmpty }

    /// `frame` kept within the Take: from 0 to the length.
    public func clamped(_ frame: Int) -> Int {
        min(max(frame, 0), lengthFrames)
    }

    /// Back (negative) or forward by `seconds` of the Take from `position`, kept within it.
    public func skipped(from position: Int, seconds: Double) -> Int {
        let target = Double(clamped(position)) + (seconds * sampleRate).rounded()
        guard !target.isNaN else { return clamped(position) }
        guard target < Double(lengthFrames) else { return lengthFrames }
        return Int(max(target, 0))
    }

    /// The first Marker after `position`, or the end when there is none.
    public func nextMarker(from position: Int) -> Int {
        let now = clamped(position)
        return clamped(markers.first { $0 > now } ?? lengthFrames)
    }

    /// The last Marker before `position`, skipping one passed within `previousMarkerGrace`, or the start.
    public func previousMarker(from position: Int) -> Int {
        let grace = Int(min(Self.previousMarkerGrace * sampleRate, Double(lengthFrames)))
        let now = clamped(position)
        return clamped(markers.last { $0 < now - grace } ?? 0)
    }

    /// The forward button: the next Marker, or with no Markers a skip forward of `skipSeconds`.
    public func forward(from position: Int) -> Int {
        skipsInsteadOfMarkers ? skipped(from: position, seconds: Self.skipSeconds) : nextMarker(from: position)
    }

    /// The back button: the previous Marker, or with no Markers a skip back of `skipSeconds`.
    public func back(from position: Int) -> Int {
        skipsInsteadOfMarkers ? skipped(from: position, seconds: -Self.skipSeconds) : previousMarker(from: position)
    }

    /// Where Play starts from `position`: there, or over from 0 at or past the end, in both apps (#30).
    public func playStart(from position: Int) -> Int {
        let now = clamped(position)
        return now >= lengthFrames ? 0 : now
    }
}

extension PositionRules {
    /// The rules for a ShowRecorder Take: its rate and its operator's Markers, as long as `lengthFrames`.
    public init(take: TakeContents, lengthFrames: Int) {
        self.init(lengthFrames: lengthFrames, sampleRate: Double(take.sampleRate), markers: take.markers.map(\.position))
    }
}
