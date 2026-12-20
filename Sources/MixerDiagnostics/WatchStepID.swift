// The guided steps of the watch (#71, 0.9.0): what the person is asked to do in the maker's app while Mixer Check
// records the Mixer's change feed. A step is a string, like `ProbeFamily`, so a step added later never makes an older
// report decoder throw. The order the steps are asked in is the watch plan's (plan PR 7.1), not this type's.

/// One step of the guided watch, as the report names it. Encoded as a bare JSON string.
public struct WatchStepID: RawRepresentable, Sendable, Hashable, Codable {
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

    /// A few seconds with nothing touched, so the feed's own chatter can be told from the person's changes.
    public static let baseline = WatchStepID(rawValue: "baseline")
    public static let renameChannel = WatchStepID(rawValue: "renameChannel")
    public static let recolorChannel = WatchStepID(rawValue: "recolorChannel")
    public static let muteChannel = WatchStepID(rawValue: "muteChannel")
    public static let moveFader = WatchStepID(rawValue: "moveFader")
    public static let changeUSBSend = WatchStepID(rawValue: "changeUSBSend")
    public static let changeInputSource = WatchStepID(rawValue: "changeInputSource")
    /// Undo every change: Mixer Check writes nothing, so the person puts the Mixer back themselves.
    public static let putItBack = WatchStepID(rawValue: "putItBack")
    /// Anything else the person wants to show.
    public static let anythingElse = WatchStepID(rawValue: "anythingElse")
}
