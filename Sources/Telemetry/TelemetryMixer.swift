import Foundation

/// The Mixer's model as mixer_link_connected sends it (#97). Stub: the table comes with the implementation.
public struct TelemetryMixerModel: Equatable, Hashable, Sendable {
    public let rawValue: String

    private init(canonical: String) {
        rawValue = canonical
    }

    /// Anything not in the table.
    public static let other = TelemetryMixerModel(canonical: "other")

    public init(reported: String) {
        self = .other
    }

    /// Every model that can be sent, besides other.
    public static let all: [TelemetryMixerModel] = []
}

/// The Mixer's firmware version as mixer_link_connected sends it (#97). Stub.
public struct TelemetryFirmware: Equatable, Hashable, Sendable {
    public let rawValue: String

    private init(kept: String) {
        rawValue = kept
    }

    public static let other = TelemetryFirmware(kept: "other")

    public init(reported: String) {
        self = .other
    }
}
