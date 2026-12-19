// The USB description (#71): everything the platform says about the USB audio interface, for the report's
// `raw.usbDescription`. Core Audio on the Mac fills nearly all of it; the iOS audio session gives the name, the
// transport, the channels, the buffer and the latency, and leaves the manufacturer, the rates and the clock nil.
//
// Nothing here can carry a serial number: the Mac's model UID is kept, its device UID never is.
//
// Every number in the JSON is finite: a non-finite value is left out when encoded (the nominal rate, which every
// description has, becomes 0), so the report's encoder never throws. Names are nil, never "". Both are applied when
// encoding, so a value changed after `init` still encodes cleanly.

/// The USB audio interface, as the platform describes it.
public struct USBDescription: Sendable, Equatable, Codable {
    /// The device's name, such as "X18/XR18".
    public var name: String
    /// The maker, as Core Audio reports it; nil on iOS.
    public var manufacturer: String?
    /// Core Audio's model UID, which names the model, not the unit; nil on iOS.
    public var modelUID: String?
    /// How the device is attached: "USB", "BuiltIn" and so on on the Mac, the port type ("USBAudio") on iOS.
    public var transport: String?
    /// The rate the device runs at now, in hertz; 0 when unknown.
    public var nominalRate: Double
    /// The rates the device offers, as Core Audio's ranges (a fixed rate is a range of one); nil on iOS.
    public var availableRateRanges: [RateRange]?
    /// The I/O buffer, in seconds (iOS `ioBufferDuration`, or the Mac's buffer frames over the rate).
    public var ioBufferSeconds: Double?
    /// The I/O buffer, in frames (Mac).
    public var bufferFrames: Int?
    /// The buffer sizes the device takes, in frames (Mac).
    public var bufferFrameRange: RateRange?
    /// The clock, when the device has a clock selector (Mac).
    public var clock: ClockFacts?
    public var input: USBSide?
    public var output: USBSide?

    public init(name: String, manufacturer: String? = nil, modelUID: String? = nil, transport: String? = nil, nominalRate: Double,
                availableRateRanges: [RateRange]? = nil, ioBufferSeconds: Double? = nil, bufferFrames: Int? = nil,
                bufferFrameRange: RateRange? = nil, clock: ClockFacts? = nil, input: USBSide? = nil, output: USBSide? = nil) {
        self.name = name
        self.manufacturer = manufacturer
        self.modelUID = modelUID
        self.transport = transport
        self.nominalRate = nominalRate
        self.availableRateRanges = availableRateRanges
        self.ioBufferSeconds = ioBufferSeconds
        self.bufferFrames = bufferFrames
        self.bufferFrameRange = bufferFrameRange
        self.clock = clock
        self.input = input
        self.output = output
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(manufacturer.nonEmpty, forKey: .manufacturer)
        try container.encodeIfPresent(modelUID.nonEmpty, forKey: .modelUID)
        try container.encodeIfPresent(transport.nonEmpty, forKey: .transport)
        try container.encode(nominalRate.isFinite ? nominalRate : 0, forKey: .nominalRate)
        try container.encodeIfPresent(availableRateRanges?.filter(\.isWellFormed), forKey: .availableRateRanges)
        try container.encodeIfPresent(ioBufferSeconds.finite, forKey: .ioBufferSeconds)
        try container.encodeIfPresent(bufferFrames, forKey: .bufferFrames)
        try container.encodeIfPresent(bufferFrameRange.wellFormed, forKey: .bufferFrameRange)
        try container.encodeIfPresent(clock, forKey: .clock)
        try container.encodeIfPresent(input, forKey: .input)
        try container.encodeIfPresent(output, forKey: .output)
    }
}

/// One direction of the interface: input or output.
public struct USBSide: Sendable, Equatable, Codable {
    /// Channels the route gives now.
    public var channelCount: Int
    /// The most channels it can give (iOS `maximumInputNumberOfChannels`).
    public var maximumChannelCount: Int?
    /// The latency, in seconds (iOS `inputLatency` and `outputLatency`).
    public var latencySeconds: Double?
    /// The device's latency, in frames (Core Audio `Latency`).
    public var latencyFrames: Int?
    /// Core Audio's safety offset, in frames.
    public var safetyOffsetFrames: Int?
    /// The device's streams in this direction (Mac).
    public var streams: [StreamFacts]?
    /// The channels, with the names the device gives them.
    public var channels: [ChannelFacts]
    /// The data sources the device offers, such as "Line" or "Mic" (Core Audio `DataSources`, iOS `dataSources`).
    public var dataSources: [String]?
    /// The data source selected now.
    public var selectedDataSource: String?

    public init(channelCount: Int, maximumChannelCount: Int? = nil, latencySeconds: Double? = nil, latencyFrames: Int? = nil,
                safetyOffsetFrames: Int? = nil, streams: [StreamFacts]? = nil, channels: [ChannelFacts] = [],
                dataSources: [String]? = nil, selectedDataSource: String? = nil) {
        self.channelCount = channelCount
        self.maximumChannelCount = maximumChannelCount
        self.latencySeconds = latencySeconds
        self.latencyFrames = latencyFrames
        self.safetyOffsetFrames = safetyOffsetFrames
        self.streams = streams
        self.channels = channels
        self.dataSources = dataSources
        self.selectedDataSource = selectedDataSource
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(channelCount, forKey: .channelCount)
        try container.encodeIfPresent(maximumChannelCount, forKey: .maximumChannelCount)
        try container.encodeIfPresent(latencySeconds.finite, forKey: .latencySeconds)
        try container.encodeIfPresent(latencyFrames, forKey: .latencyFrames)
        try container.encodeIfPresent(safetyOffsetFrames, forKey: .safetyOffsetFrames)
        try container.encodeIfPresent(streams, forKey: .streams)
        try container.encode(channels, forKey: .channels)
        try container.encodeIfPresent(dataSources, forKey: .dataSources)
        try container.encodeIfPresent(selectedDataSource.nonEmpty, forKey: .selectedDataSource)
    }
}

/// One channel, from 1, with the name and label the device gives it; nil, never "", when it gives none.
public struct ChannelFacts: Sendable, Equatable, Codable {
    public var number: Int
    /// The device's name for the channel (Core Audio `ElementName`, iOS `channelName`).
    public var name: String?
    /// The channel's label (iOS `channelLabel`, as its number), when the platform has one.
    public var label: String?

    public init(number: Int, name: String? = nil, label: String? = nil) {
        self.number = number
        self.name = name.nonEmpty
        self.label = label.nonEmpty
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(number, forKey: .number)
        try container.encodeIfPresent(name.nonEmpty, forKey: .name)
        try container.encodeIfPresent(label.nonEmpty, forKey: .label)
    }
}

/// One Core Audio stream: its physical format, the formats it offers and its own latency.
public struct StreamFacts: Sendable, Equatable, Codable {
    /// The format the hardware runs at now (`kAudioStreamPropertyPhysicalFormat`).
    public var physicalFormat: StreamFormat?
    /// The formats the hardware offers (`AvailablePhysicalFormats`).
    public var availableFormats: [StreamFormat]?
    /// The stream's latency, in frames (`kAudioStreamPropertyLatency`).
    public var latencyFrames: Int?

    public init(physicalFormat: StreamFormat? = nil, availableFormats: [StreamFormat]? = nil, latencyFrames: Int? = nil) {
        self.physicalFormat = physicalFormat
        self.availableFormats = availableFormats
        self.latencyFrames = latencyFrames
    }
}

/// A stream format: the rate, the bits, the format ID and the channels per frame.
public struct StreamFormat: Sendable, Equatable, Codable {
    public var sampleRate: Double?
    /// The rates an available format covers (Core Audio's `mSampleRateRange`).
    public var sampleRateRange: RateRange?
    public var bitsPerChannel: Int
    /// The format ID as four characters, such as "lpcm" (`fourCharacterCode`).
    public var formatID: String
    public var channelsPerFrame: Int

    public init(sampleRate: Double?, sampleRateRange: RateRange? = nil, bitsPerChannel: Int, formatID: String, channelsPerFrame: Int) {
        self.sampleRate = sampleRate
        self.sampleRateRange = sampleRateRange
        self.bitsPerChannel = bitsPerChannel
        self.formatID = formatID
        self.channelsPerFrame = channelsPerFrame
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(sampleRate.finite, forKey: .sampleRate)
        try container.encodeIfPresent(sampleRateRange.wellFormed, forKey: .sampleRateRange)
        try container.encode(bitsPerChannel, forKey: .bitsPerChannel)
        try container.encode(formatID, forKey: .formatID)
        try container.encode(channelsPerFrame, forKey: .channelsPerFrame)
    }

    /// A Core Audio four-character code as its four characters, such as "lpcm"; as "0x" and 8 hex digits when any byte
    /// isn't printable ASCII.
    public static func fourCharacterCode(_ code: UInt32) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }
        guard bytes.allSatisfy({ (0x20...0x7E).contains($0) }) else {
            let hex = String(code, radix: 16, uppercase: true)
            return "0x" + String(repeating: "0", count: 8 - hex.count) + hex
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// A range of rates or buffer sizes: a Core Audio `AudioValueRange`.
public struct RateRange: Sendable, Equatable, Hashable, Codable {
    public var minimum: Double
    public var maximum: Double

    public init(minimum: Double, maximum: Double) {
        self.minimum = minimum
        self.maximum = maximum
    }

    /// Both ends finite, and the minimum at most the maximum. Ranges that aren't are left out of the JSON.
    public var isWellFormed: Bool { minimum.isFinite && maximum.isFinite && minimum <= maximum }

    /// The range between two values in either order; nil when either isn't finite.
    public static func finite(minimum: Double, maximum: Double) -> RateRange? {
        guard minimum.isFinite, maximum.isFinite else { return nil }
        return RateRange(minimum: Swift.min(minimum, maximum), maximum: Swift.max(minimum, maximum))
    }
}

/// The device's clock, when it has a clock selector.
public struct ClockFacts: Sendable, Equatable, Codable {
    /// Core Audio's clock domain: devices in one domain share a clock; 0 when unknown.
    public var domain: Int?
    /// The ID of the clock source selected now.
    public var source: Int?
    /// Every clock source the device offers, with its name.
    public var sources: [ClockSourceFacts]?

    public init(domain: Int? = nil, source: Int? = nil, sources: [ClockSourceFacts]? = nil) {
        self.domain = domain
        self.source = source
        self.sources = sources
    }
}

/// One clock source: its ID and the name Core Audio gives it (`ClockSourceNameForIDCFString`).
public struct ClockSourceFacts: Sendable, Equatable, Codable {
    public var id: Int
    public var name: String?

    public init(id: Int, name: String?) {
        self.id = id
        self.name = name.nonEmpty
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(name.nonEmpty, forKey: .name)
    }
}

/// Describes the USB audio interface: Core Audio on the Mac, the audio session on iOS, a fake in tests. Nil when there
/// is no audio route to describe.
public protocol USBDescriber: Sendable {
    func describe() async -> USBDescription?
}

extension Optional where Wrapped == String {
    /// Nil for "", so a name is nil, never empty.
    var nonEmpty: String? { self.flatMap { $0.isEmpty ? nil : $0 } }
}

extension Optional where Wrapped == Double {
    /// Nil for a value that isn't finite.
    var finite: Double? { self.flatMap { $0.isFinite ? $0 : nil } }
}

extension Optional where Wrapped == RateRange {
    /// Nil for a range that isn't well formed.
    var wellFormed: RateRange? { self.flatMap { $0.isWellFormed ? $0 : nil } }
}
