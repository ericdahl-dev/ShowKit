import Foundation

// Raw protocol bytes in Mixer Check's report (#71): every probe reply, dump entry and watch event is kept as bytes, so
// a Mixer the apps don't support yet can be studied from the report alone, with a decoded view beside them. The bytes are always redacted first
// (`Redactor`): an address, a MAC, the network name or a serial never reaches the report, and an address on the
// privacy denylist (`PrivacyDenylist`) is dropped whole.

/// Redacted bytes, as base64, with what was masked. Made by `Redactor.capture`, never directly from unredacted bytes.
public struct RawBytes: Sendable, Equatable, Codable {
    /// The redacted bytes, base64-encoded. Empty when `droppedForPrivacy`.
    public var base64: String
    /// How many bytes `base64` holds.
    public var length: Int
    /// How many bytes there were before any cut. More than `length` when the capture was cut at its limit.
    public var originalLength: Int
    /// Where the bytes were masked, in offsets into the kept bytes.
    public var redactions: [Redaction]
    /// A readable view of the kept bytes (`RawDecoders`), made from the redacted bytes, never the originals. Nil when
    /// the capture asked for none, and always when `droppedForPrivacy`.
    public var decoded: DecodedView?
    /// The bytes were dropped whole, because their address is on the privacy denylist.
    public var droppedForPrivacy: Bool

    /// Internal, so only `Redactor.capture` makes one; a report decodes them.
    init(base64: String, length: Int, originalLength: Int, redactions: [Redaction] = [], decoded: DecodedView? = nil,
         droppedForPrivacy: Bool = false) {
        self.base64 = base64
        self.length = length
        self.originalLength = originalLength
        self.redactions = redactions
        self.decoded = decoded
        self.droppedForPrivacy = droppedForPrivacy
    }

    /// Whether the bytes were cut at the capture's limit.
    public var isTruncated: Bool { length < originalLength }

    /// The kept bytes, decoded from `base64`: empty when dropped, or when `base64` isn't valid.
    public var bytes: [UInt8] { Data(base64Encoded: base64).map { [UInt8]($0) } ?? [] }
}

/// One place in the bytes that was masked, at the same length: `length` bytes from `offset`.
public struct Redaction: Sendable, Equatable, Hashable, Codable {
    public var offset: Int
    public var length: Int
    public var kind: RedactionKind

    public init(offset: Int, length: Int, kind: RedactionKind) {
        self.offset = offset
        self.length = length
        self.kind = kind
    }
}

/// What a redaction masked. Raw values are part of the report. A string, not an enum, so a kind added in a later
/// release never makes an older report decoder throw: an unknown kind decodes and encodes as it is. Encoded as a bare
/// JSON string.
public struct RedactionKind: RawRepresentable, Sendable, Hashable, Codable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    /// An IPv4 address written as text: its digits became `x`.
    public static let ipv4Text = RedactionKind(rawValue: "ipv4Text")
    /// An IPv6 address written as text: its hex digits became `x`.
    public static let ipv6Text = RedactionKind(rawValue: "ipv6Text")
    /// A MAC address written as text: its hex digits became `x`.
    public static let macText = RedactionKind(rawValue: "macText")
    /// A known address (the device's, the Mixer's, the netmask, the broadcast or the gateway) as binary: zero bytes.
    public static let knownAddressBinary = RedactionKind(rawValue: "knownAddressBinary")
    /// The Mixer's network name, wherever it appeared: every byte became `x`.
    public static let networkName = RedactionKind(rawValue: "networkName")
    /// A serial number field, such as the WING identity reply's: every byte became `x`.
    public static let serial = RedactionKind(rawValue: "serial")
    /// The value of a key on the privacy denylist inside a text line, such as a Soundcraft Ui `SETS^…wifi.ssid^` line:
    /// every byte became `x`.
    public static let deniedValue = RedactionKind(rawValue: "deniedValue")
}

/// Raw bytes received at a time, in milliseconds from the start of the step that received them.
public struct TimedRaw: Sendable, Equatable, Codable {
    public var atMilliseconds: Int
    public var bytes: RawBytes

    public init(atMilliseconds: Int, bytes: RawBytes) {
        self.atMilliseconds = atMilliseconds
        self.bytes = bytes
    }
}

/// Raw bytes read from an address (an OSC path or a Soundcraft Ui key). When the address is on the privacy denylist
/// the address stays, so the report shows that it was read and dropped, but the bytes don't.
public struct AddressedRaw: Sendable, Equatable, Codable {
    public var address: String
    public var bytes: RawBytes

    public init(address: String, bytes: RawBytes) {
        self.address = address
        self.bytes = bytes
    }
}
