import Destinations
import Foundation

/// What a Take's `Take.json` holds: when and how it was recorded, and each USB Channel's Stem and
/// Source as frozen at record time. Written when the Take starts, so it survives a crash.
public struct TakeMetadata: Codable, Equatable, Sendable {
    public struct USBChannel: Codable, Equatable, Sendable {
        public struct Color: Codable, Equatable, Sendable {
            public var hue: String
            public var inverted: Bool

            public init(hue: String, inverted: Bool) {
                self.hue = hue
                self.inverted = inverted
            }
        }

        public var usbChannel: Int
        public var stemFile: String
        public var name: String
        public var hasMixerName: Bool
        /// True when the Take started with no Mixer name for this channel and the Mixer's arrived during it.
        /// Nil otherwise, and in Takes made before late names existed.
        public var nameArrivedLate: Bool?
        public var color: Color
        public var muted: Bool?
        public var fader: Float?
        public var inputSource: Int?
        /// This channel's loudest peak during the Take (from the press, not the Pre-roll), and its average
        /// level, in dBFS: the power average of the VU levels (see `TakeLevels`). Nil in Takes made before
        /// levels were recorded; -80 for a silent channel.
        public var peakDbfs: Double?
        public var averageDbfs: Double?
        /// 2 when this entry is a stereo pair recorded as one interleaved file (#1088): `usbChannel` and the next one, left
        /// and right, in `stemFile`. Nil for a mono Stem, and in Takes made before stereo files existed.
        public var channels: Int?

        /// The USB Channels this entry's file holds: one, or two for a stereo pair.
        public var channelCount: Int { channels ?? 1 }

        public init(
            usbChannel: Int, stemFile: String, name: String, hasMixerName: Bool, nameArrivedLate: Bool? = nil, color: Color,
            muted: Bool? = nil, fader: Float? = nil, inputSource: Int? = nil, peakDbfs: Double? = nil, averageDbfs: Double? = nil
        ) {
            self.usbChannel = usbChannel
            self.stemFile = stemFile
            self.name = name
            self.hasMixerName = hasMixerName
            self.nameArrivedLate = nameArrivedLate
            self.color = color
            self.muted = muted
            self.fader = fader
            self.inputSource = inputSource
            self.peakDbfs = peakDbfs
            self.averageDbfs = averageDbfs
        }
    }

    public var show: String
    public var take: Int
    public var startedAt: Date
    public var sampleRate: Int
    /// Samples since local midnight at the start of the Take, as in every Stem's bext.
    public var timeReference: UInt64
    public var usbChannels: [USBChannel]

    /// The USB Channels the Take recorded: a stereo pair in one file counts as its two (#1088).
    public var recordedChannelCount: Int { usbChannels.reduce(0) { $0 + $1.channelCount } }
    /// Markers placed during the Take, in the order they were placed.
    public var markers: [Marker] = []

    /// How many frames at the start of the Take (and of every Stem) are Pre-roll: audio from before record
    /// was pressed. `timeReference` is the wall-clock start of those frames. Nil when there was none.
    public var preRollFrames: Int?

    /// Stretches of the Take missing from one Copy, held there as silence, in order.
    public var gaps: [Gap] = []

    /// A stretch of the Take, in samples from its start, missing from one Copy.
    public struct Gap: Codable, Equatable, Sendable {
        public var copy: DestinationKind
        public var start: Int
        public var end: Int

        public init(copy: DestinationKind, start: Int, end: Int) {
            self.copy = copy
            self.start = start
            self.end = end
        }
    }

    /// Drive only (#196, ADR 0006): the stretches the Device recorded because the Drive couldn't take them, in
    /// order. Each is its own folder of Stems in the Device's Take folder, whose first frame is the stretch's
    /// start; Repair moves them into the Drive Copy and removes the Take from the Device. Nil for a Take with
    /// two Copies.
    public var standIns: [StandIn]?

    /// Drive only (#630): true for a Take recorded with Drive only on, so one the Device holds can be found and moved to
    /// the Drive later. Nil (left out of Take.json) for any other Take, and for one recorded before this field.
    public var driveOnly: Bool?

    /// Why this Take started without its Drive Copy (#814): the Drive wasn't available at the press, or failed there
    /// and the Take fell back to the Device. Nil (left out of Take.json) when the Drive was there from the press.
    public var driveNote: String?

    /// Copies Stop gave up on, or a Drive Copy whose write failed (#320, #817): their Stems may be unfinalized, with a header shorter than the audio on disk,
    /// and Repair left them alone. A later launch finishes and repairs them once their Destination is back. Nil (left
    /// out of Take.json) when Stop waited for every Copy.
    public var abandonedCopies: [DestinationKind]?

    /// Each time the Drive was lost during the Take (ShowRecorder #602), in order: a Drive can be lost, come back and be
    /// lost again. Nil (left out of Take.json) when it never was.
    public var driveLost: [DriveLoss]?

    /// The Drive lost once: when that was noticed, and where in the Take.
    public struct DriveLoss: Codable, Equatable, Sendable {
        /// When the loss was noticed.
        public var at: Date
        /// The Take frame the Drive's writer had reached when the loss was noticed.
        public var frame: Int
        /// The last Take frame a finished full sync (`F_FULLFSYNC`) had put on the Drive: its Gap starts here.
        public var confirmedFrame: Int

        public init(at: Date, frame: Int, confirmedFrame: Int) {
            self.at = at
            self.frame = frame
            self.confirmedFrame = confirmedFrame
        }
    }

    public struct StandIn: Codable, Equatable, Sendable {
        public var start: Int
        public var end: Int

        public init(start: Int, end: Int) {
            self.start = start
            self.end = end
        }

        /// The folder, in the Device's Take folder, holding this stretch's Stems.
        public var folderName: String { "Stand-in \(start)" }
    }

    /// Stretches of one Copy that were lost because its writer couldn't keep up, written as silence of the
    /// exact length so the Stems stay as long as the Take. Unlike a Gap, Repair doesn't fill them (yet).
    public var dropouts: [Dropout] = []

    public struct Dropout: Codable, Equatable, Sendable {
        public var copy: DestinationKind
        public var start: Int
        public var end: Int

        public init(copy: DestinationKind, start: Int, end: Int) {
            self.copy = copy
            self.start = start
            self.end = end
        }
    }

    /// Renames made on the Mixer during the Take, in the order they happened. The Stems keep the names they
    /// started with (or, for a Take that started without Mixer names, got when it ended). Nil when there
    /// were none, and in Takes made before the rename log existed.
    public var renames: [Rename]?

    /// Every preamp gain ShowRecorder changed on the Mixer during this Take (#450). Nil when there were none, and in
    /// Takes made before the gain log existed.
    public var gainChanges: [GainChange]?

    /// Every change to what the Mixer routes to a USB Channel during this Take (#21): the Stem keeps its name and goes
    /// on recording the new Source. Nil when there were none, and in Takes made before this log existed.
    public var routingChanges: [RoutingChange]?

    /// One preamp gain change on the Mixer, by auto-gain, clip protection or Undo, with what Mix Hold moved to keep
    /// the mix the same. Logged in the Take during a Take (with `position`) and in the Show between Takes.
    public struct GainChange: Codable, Equatable, Sendable {
        public enum Reason: Codable, Equatable, Sendable {
            case autoGain
            case clipProtection
            case undo
            /// A reason from a newer ShowRecorder, kept as written so the Take still opens and saves it unchanged. Only
            /// for text this version doesn't know: make a Reason from text with `init(rawValue:)`.
            case other(String)

            /// "auto-gain", "clip protection" or "undo", as the operator reads it.
            public var word: String {
                switch self {
                case .autoGain: "auto-gain"
                case .clipProtection: "clip protection"
                case .undo: "undo"
                case .other(let text): text
                }
            }

            /// What `Take.json` stores.
            public var rawValue: String {
                switch self {
                case .autoGain: "autoGain"
                case .clipProtection: "clipProtection"
                case .undo: "undo"
                case .other(let text): text
                }
            }

            public init(rawValue: String) {
                self = [Self.autoGain, .clipProtection, .undo].first { $0.rawValue == rawValue } ?? .other(rawValue)
            }

            public init(from decoder: any Decoder) throws {
                self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
            }

            public func encode(to encoder: any Encoder) throws {
                var container = encoder.singleValueContainer()
                try container.encode(rawValue)
            }
        }

        /// A setting Mix Hold moved: a threshold, the fader or a send on a Mixer channel, as the Mixer holds it.
        public struct Compensation: Codable, Equatable, Sendable {
            public var channel: Int
            /// "gate threshold", "compressor threshold", "fader", "send 3" and so on.
            public var setting: String
            public var fromDb: Double
            public var toDb: Double

            public init(channel: Int, setting: String, fromDb: Double, toDb: Double) {
                self.channel = channel
                self.setting = setting
                self.fromDb = fromDb
                self.toDb = toDb
            }
        }

        /// Samples from the Take's start; nil between Takes.
        public var position: Int?
        /// When it happened.
        public var at: Date?
        public var usbChannel: Int
        /// The Mixer's input channel and the preamp behind it.
        public var channel: Int
        public var headamp: Int
        public var fromGainDb: Double
        public var toGainDb: Double
        public var reason: Reason
        public var compensations: [Compensation]

        public init(position: Int? = nil, at: Date? = nil, usbChannel: Int, channel: Int, headamp: Int, fromGainDb: Double,
                    toGainDb: Double, reason: Reason, compensations: [Compensation]) {
            self.position = position
            self.at = at
            self.usbChannel = usbChannel
            self.channel = channel
            self.headamp = headamp
            self.fromGainDb = fromGainDb
            self.toGainDb = toGainDb
            self.reason = reason
            self.compensations = compensations
        }
    }

    /// A USB Channel re-patched on the Mixer at a point in the Take, in samples from its start: from then on it carries
    /// `to` (a Source's name) instead of `from`.
    public struct RoutingChange: Codable, Equatable, Sendable {
        public var position: Int
        public var usbChannel: Int
        public var from: String
        public var to: String

        public init(position: Int, usbChannel: Int, from: String, to: String) {
            self.position = position
            self.usbChannel = usbChannel
            self.from = from
            self.to = to
        }
    }

    /// A Source renamed on the Mixer at a point in the Take, in samples from its start.
    public struct Rename: Codable, Equatable, Sendable {
        public var position: Int
        public var usbChannel: Int
        public var from: String
        public var to: String

        public init(position: Int, usbChannel: Int, from: String, to: String) {
            self.position = position
            self.usbChannel = usbChannel
            self.from = from
            self.to = to
        }
    }

    /// What Repair did about each Gap, once the Take had ended.
    public var repairs: [Repair] = []

    public struct Repair: Codable, Equatable, Sendable {
        public enum Outcome: String, Codable, Sendable {
            case repaired
            /// The other Copy didn't have those samples either, or they couldn't be copied.
            case failed

            /// "Repaired" or "Repair failed", as the operator reads it.
            public var word: String {
                switch self {
                case .repaired: "Repaired"
                case .failed: "Repair failed"
                }
            }
        }

        public var copy: DestinationKind
        public var start: Int
        public var end: Int
        public var outcome: Outcome

        public init(copy: DestinationKind, start: Int, end: Int, outcome: Outcome) {
            self.copy = copy
            self.start = start
            self.end = end
            self.outcome = outcome
        }
    }

    /// How a Copy of the Take ended up, from its Gaps and what Repair did about them.
    public func outcome(ofCopy copy: DestinationKind) -> CopyOutcome {
        guard gaps.contains(where: { $0.copy == copy }) else { return .complete }
        let results = repairs.filter { $0.copy == copy }
        if results.isEmpty { return .hasGaps }
        return results.contains { $0.outcome != .repaired } ? .repairFailed : .repaired
    }

    /// A named point in the Take, in samples from its start.
    public struct Marker: Codable, Equatable, Sendable {
        public enum Origin: Codable, Equatable, Sendable {
            case `operator`
            /// Placed by the recorder where a Copy's audio was lost.
            case dropout
            /// Placed where ShowRecorder changed a preamp's gain on the Mixer (#450).
            case gain
            /// Placed where the Mixer's USB routing changed during the Take (#21).
            case routing
            /// A kind from a newer ShowRecorder, kept as written: the Take still opens, and saving it keeps the kind.
            /// Not the operator's, so it can't be renamed here. Only for text this version doesn't know: make an Origin from
            /// text with `init(rawValue:)`.
            case other(String)

            /// What `Take.json` stores.
            public var rawValue: String {
                switch self {
                case .operator: "operator"
                case .dropout: "dropout"
                case .gain: "gain"
                case .routing: "routing"
                case .other(let text): text
                }
            }

            public init(rawValue: String) {
                self = [Self.operator, .dropout, .gain, .routing].first { $0.rawValue == rawValue } ?? .other(rawValue)
            }

            public init(from decoder: any Decoder) throws {
                self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
            }

            public func encode(to encoder: any Encoder) throws {
                var container = encoder.singleValueContainer()
                try container.encode(rawValue)
            }
        }

        public var position: Int
        public var name: String
        public var origin: Origin

        public init(position: Int, name: String, origin: Origin) {
            self.position = position
            self.name = name
            self.origin = origin
        }
    }

    /// The operator's Markers, in the order they were placed. A Dropout Marker isn't one.
    public var operatorMarkers: [Marker] { markers.filter { $0.origin == .operator } }

    /// The Markers every Stem carries as a cue point: the operator's and the routing changes (#21). A Copy's Stems
    /// also carry a Dropout cue where that Copy lost audio.
    public var stemCueMarkers: [Marker] { markers.filter { $0.origin == .operator || $0.origin == .routing } }

    /// The Dropout Markers, one at each place in the Take that lost audio.
    public var dropoutMarkers: [Marker] { markers.filter { $0.origin == .dropout } }

    /// How many places in the Take lost audio (one Dropout Marker each).
    public var dropoutCount: Int { dropoutMarkers.count }

    /// The name an operator Marker gets when it isn't given one: "Marker 3" for the third.
    public var nextMarkerName: String { "Marker \(operatorMarkers.count + 1)" }

    /// The index among the operator's Markers of `markers[place]`, which is how a rename names it; nil for
    /// a Dropout Marker, which can't be renamed, or a place past the end.
    public func operatorIndex(ofMarkerAt place: Int) -> Int? {
        guard markers.indices.contains(place), markers[place].origin == .operator else { return nil }
        return markers[..<place].count { $0.origin == .operator }
    }

    /// Where in `markers` the operator Marker at `operatorIndex` is; nil when there are fewer operator Markers.
    public func place(ofOperatorMarker operatorIndex: Int) -> Int? {
        let places = markers.indices.filter { markers[$0].origin == .operator }
        return places.indices.contains(operatorIndex) ? places[operatorIndex] : nil
    }

    public static let fileName = "Take.json"

    /// "Take 01": a Take's name, and the name of its folder in every Copy.
    public static func name(take: Int) -> String {
        String(format: "Take %02d", take)
    }

    /// Fields from a newer ShowRecorder, kept from `read` to `write`. Nil in a Take this version wrote.
    public private(set) var unknownFields: UnknownFields?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case show, take, startedAt, sampleRate, timeReference, usbChannels, markers, gaps, repairs, preRollFrames, dropouts, renames, gainChanges, routingChanges, standIns, driveOnly, driveNote, abandonedCopies, driveLost
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        show = try c.decode(String.self, forKey: .show)
        take = try c.decode(Int.self, forKey: .take)
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        sampleRate = try c.decode(Int.self, forKey: .sampleRate)
        timeReference = try c.decode(UInt64.self, forKey: .timeReference)
        usbChannels = try c.decode([USBChannel].self, forKey: .usbChannels)
        markers = try c.decodeIfPresent([Marker].self, forKey: .markers) ?? []  // Takes recorded before Markers existed
        gaps = try c.decodeIfPresent([Gap].self, forKey: .gaps) ?? []  // Takes recorded before Gaps existed
        repairs = try c.decodeIfPresent([Repair].self, forKey: .repairs) ?? []
        preRollFrames = try c.decodeIfPresent(Int.self, forKey: .preRollFrames)
        dropouts = try c.decodeIfPresent([Dropout].self, forKey: .dropouts) ?? []  // Takes recorded before Dropouts existed
        renames = try c.decodeIfPresent([Rename].self, forKey: .renames)
        gainChanges = try c.decodeIfPresent([GainChange].self, forKey: .gainChanges)
        routingChanges = try c.decodeIfPresent([RoutingChange].self, forKey: .routingChanges)
        standIns = try c.decodeIfPresent([StandIn].self, forKey: .standIns)
        driveOnly = try c.decodeIfPresent(Bool.self, forKey: .driveOnly)
        driveNote = try c.decodeIfPresent(String.self, forKey: .driveNote)
        abandonedCopies = try c.decodeIfPresent([DestinationKind].self, forKey: .abandonedCopies)
        driveLost = try c.decodeIfPresent([DriveLoss].self, forKey: .driveLost)  // Takes recorded before #602
    }

    public init(show: String, take: Int, startedAt: Date, sampleRate: Int, timeReference: UInt64, usbChannels: [USBChannel], markers: [Marker] = []) {
        self.show = show
        self.take = take
        self.startedAt = startedAt
        self.sampleRate = sampleRate
        self.timeReference = timeReference
        self.usbChannels = usbChannels
        self.markers = markers
    }

    /// What `write(to:)` puts in `Take.json`.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(self)
        return try unknownFields?.merged(into: data) ?? data
    }

    /// Writes `Take.json` into `takeFolder`, replacing any earlier one.
    public func write(to takeFolder: URL) throws {
        try encoded().write(to: takeFolder.appending(path: Self.fileName), options: .atomic)
    }

    /// Reads `Take.json` from `takeFolder`. Throws when it is missing or can't be decoded.
    public static func read(fromTakeFolder takeFolder: URL) throws -> TakeMetadata {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let data = try Data(contentsOf: takeFolder.appending(path: fileName))
        var metadata = try decoder.decode(TakeMetadata.self, from: data)
        metadata.unknownFields = UnknownFields.find(in: data, known: Set(CodingKeys.allCases.map(\.rawValue)))
        return metadata
    }
}

/// How one Copy of an ended Take stands.
public enum CopyOutcome: String, Sendable, Equatable {
    case complete
    case hasGaps
    case repaired
    case repairFailed

    /// The outcome as the operator reads it: "complete", "has Gaps", "Repaired" or "Repair failed".
    public var word: String {
        switch self {
        case .complete: "complete"
        case .hasGaps: "has Gaps"
        case .repaired: TakeMetadata.Repair.Outcome.repaired.word
        case .repairFailed: TakeMetadata.Repair.Outcome.failed.word
        }
    }
}
