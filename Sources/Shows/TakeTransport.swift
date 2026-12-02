import BroadcastWave
import TakeFile
import Foundation

/// Where playback of one Take stands (#1257, and SoundcheckPlayer #531): position in frames, playing or paused, skips,
/// Marker jumps and solo. Pure: the player engine moves the audio and reports how far it got with `reached(frame:)`.
public struct TakeTransport: Equatable, Sendable {
    /// How far one skip back or forward goes.
    public static let skipSeconds: Double = 10
    /// Jumping to the previous Marker within this long after one goes to the one before it, as on a CD player.
    public static let previousMarkerGrace: Double = 2

    public let take: TakeContents
    /// The Take's length: its longest Stem, in frames.
    public let lengthFrames: Int
    public private(set) var position: Int = 0
    public private(set) var isPlaying = false
    /// The first USB Channel of the soloed Stem, or nil for every Stem.
    public private(set) var soloChannel: Int?

    public init(take: TakeContents, lengthFrames: Int) {
        self.take = take
        self.lengthFrames = max(lengthFrames, 0)
    }

    /// A transport for `take`, as long as its longest Stem file. A Stem that can't be read counts as empty.
    public static func open(_ take: TakeContents) -> TakeTransport {
        let frames = take.stems.compactMap { try? StemFile.inspect($0.file).frameCount }.max() ?? 0
        return TakeTransport(take: take, lengthFrames: Int(clamping: frames))
    }

    public var sampleRate: Int { max(take.sampleRate, 1) }
    public var seconds: Double { Double(position) / Double(sampleRate) }
    public var lengthSeconds: Double { Double(lengthFrames) / Double(sampleRate) }
    /// The operator's Markers in Take order, by position.
    public var markers: [TakeMetadata.Marker] { take.markers.sorted { $0.position < $1.position } }

    /// Plays from the position, or from the start when it is at the end.
    public mutating func play() {
        guard lengthFrames > 0 else { return }
        if position >= lengthFrames { position = 0 }
        isPlaying = true
    }

    public mutating func pause() { isPlaying = false }

    public mutating func seek(toFrame frame: Int) {
        position = min(max(frame, 0), lengthFrames)
    }

    /// Back (negative) or forward by `seconds`, kept within the Take.
    public mutating func skip(seconds: Double) {
        seek(toFrame: position + Int((seconds * Double(sampleRate)).rounded()))
    }

    /// To the first Marker after the position, or the end when there is none.
    public mutating func nextMarker() {
        seek(toFrame: markers.first { $0.position > position }?.position ?? lengthFrames)
    }

    /// To the last Marker before the position (skipping one just passed within `previousMarkerGrace`), or the start.
    public mutating func previousMarker() {
        let grace = Int(Self.previousMarkerGrace * Double(sampleRate))
        seek(toFrame: markers.last { $0.position < position - grace }?.position ?? 0)
    }

    /// What the engine has played up to. At the end, playback stops there.
    public mutating func reached(frame: Int) {
        seek(toFrame: frame)
        if position >= lengthFrames { isPlaying = false }
    }

    /// Solos the Stem that holds `usbChannel` (both channels of a stereo pair), or plays every Stem again when that
    /// Stem is already soloed or `usbChannel` is nil. A channel with no Stem changes nothing.
    public mutating func solo(usbChannel: Int?) {
        guard let usbChannel else { soloChannel = nil; return }
        guard let stem = take.stem(forUSBChannel: usbChannel), let first = stem.usbChannels.first else { return }
        soloChannel = soloChannel == first ? nil : first
    }

    /// Whether `stem` is heard: every Stem with no solo, else only the soloed one.
    public func isAudible(_ stem: TakeContents.Stem) -> Bool {
        guard let soloChannel else { return true }
        return stem.usbChannels.first == soloChannel
    }
}
