// The protocol families Mixer Check probes (#71). A family is a string, not an enum, so a family added in a later
// release never makes an older report decoder throw: an unknown family decodes and encodes as it is.

/// A Mixer protocol family, as the report names it. Encoded as a bare JSON string.
public struct ProbeFamily: RawRepresentable, Sendable, Hashable, Codable {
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

    /// Behringer X Air (XR12, XR16, XR18, MR18): OSC over UDP 10024.
    public static let behringerXAir = ProbeFamily(rawValue: "behringer.xair")
    /// Behringer X32 and Midas M32: OSC over UDP 10023.
    public static let behringerX32 = ProbeFamily(rawValue: "behringer.x32")
    /// Behringer WING: `WING?` over UDP 2222, then OSC over UDP 2223.
    public static let behringerWing = ProbeFamily(rawValue: "behringer.wing")
    /// Yamaha TF, DM3, CL and QL: the Remote Control Protocol, text lines over TCP 49280.
    public static let yamahaRCP = ProbeFamily(rawValue: "yamaha.rcp")
    /// Allen & Heath SQ, CQ, Qu, Avantis and dLive: MIDI over TCP 51325.
    public static let allenHeathMIDI = ProbeFamily(rawValue: "ah.midi")
    /// Soundcraft Ui: text lines over a WebSocket on port 80.
    public static let soundcraftUi = ProbeFamily(rawValue: "soundcraft.ui")
}
