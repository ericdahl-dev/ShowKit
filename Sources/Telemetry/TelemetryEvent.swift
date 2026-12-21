import Foundation

/// The fixed list of usage events (ADR 0007). Counts and kinds only: never Show names, venues or notes, Channel
/// names, Template names, audio or file paths; never a Mixer's network name, IP address, serial or MAC address, nor an
/// audio device's name. What a Mixer or device reports about itself reaches an event only through a fixed list
/// (`TelemetryMixerModel`, `TelemetryFirmware`), so a name the operator set can't. A new event is a new case here, so
/// the list stays reviewable.
public enum TelemetryEvent: Equatable, Sendable {
    case appOpened
    /// `mixerFamily` is the Mixer family of the Ready USB audio device ("xAir", "x32", "wing"), read from the device's
    /// name (`MixerFamily(audioInterfaceName:)`, through `MixerSession.ready(family:)`), whether or not the Mixer Link
    /// is connected; nil when the Ready input isn't a Mixer family. Not a sign of a Link: that is mixer_link_connected.
    /// `audioDevice` is the Ready USB audio device as a fixed token (#97), from `TelemetryAudioDevice(audioInterfaceName:)`
    /// in MixerLink, never its name; nil, and left out, until the app passes it.
    case takeStarted(channelCount: Int, destinations: TelemetryDestinations, mixerFamily: String?, audioDevice: TelemetryAudioDevice? = nil)
    case takeStopped(seconds: Int, channelCount: Int, dropouts: Int, cause: TakeStopCause)
    case showCreated
    case showDeleted
    case driveConnected
    case driveLost
    /// The Mixer Link came up: the family that reads the Mixer's model, and its model and firmware, each through its
    /// fixed list (#97). Never its network name, serial or address.
    case mixerLinkConnected(mixerFamily: String, mixerModel: TelemetryMixerModel, firmware: TelemetryFirmware)
    /// A Mixer Link connect failed (#97): sent once per failed connect attempt chain (`MixerSession`), never per retry.
    case mixerLinkFailed(reason: MixerLinkFailureReason)
    /// A Mixer Link feature was used (#97): once per feature per app session (`MixerSession.featureUsed(_:)`).
    case mixerFeatureUsed(feature: MixerFeature)
    case trialStarted
    case proBought

    public var name: String {
        switch self {
        case .appOpened: "app_opened"
        case .takeStarted: "take_started"
        case .takeStopped: "take_stopped"
        case .showCreated: "show_created"
        case .showDeleted: "show_deleted"
        case .driveConnected: "drive_connected"
        case .driveLost: "drive_lost"
        case .mixerLinkConnected: "mixer_link_connected"
        case .mixerLinkFailed: "mixer_link_failed"
        case .mixerFeatureUsed: "mixer_feature_used"
        case .trialStarted: "trial_started"
        case .proBought: "pro_bought"
        }
    }

    public var properties: [String: TelemetryValue] {
        switch self {
        case let .takeStarted(channelCount, destinations, mixerFamily, audioDevice):
            var properties: [String: TelemetryValue] = [
                "channel_count": .int(channelCount), "destinations": .string(destinations.rawValue),
            ]
            if let mixerFamily { properties["mixer_family"] = .string(mixerFamily) }
            if let audioDevice { properties["audio_device"] = .string(audioDevice.rawValue) }
            return properties
        case let .takeStopped(seconds, channelCount, dropouts, cause):
            return [
                "seconds": .int(seconds), "channel_count": .int(channelCount), "dropouts": .int(dropouts),
                "cause": .string(cause.rawValue),
            ]
        case let .mixerLinkConnected(mixerFamily, mixerModel, firmware):
            return [
                "mixer_family": .string(mixerFamily), "mixer_model": .string(mixerModel.rawValue),
                "firmware": .string(firmware.rawValue),
            ]
        case let .mixerLinkFailed(reason):
            return ["reason": .string(reason.rawValue)]
        case let .mixerFeatureUsed(feature):
            return ["feature": .string(feature.rawValue)]
        case .appOpened, .showCreated, .showDeleted, .driveConnected, .driveLost, .trialStarted, .proBought:
            return [:]
        }
    }
}

/// An event property's value.
public enum TelemetryValue: Equatable, Sendable {
    case int(Int)
    case string(String)
    case bool(Bool)
}

/// Where a Take was written: the "Record to" choice.
public enum TelemetryDestinations: String, Sendable {
    case device
    case driveOnly = "drive_only"
    case both
}

/// What ended a Take, in `TakeEnd.Reason`'s terms.
public enum TakeStopCause: String, Sendable {
    /// Record was stopped: by the operator, a Mixer Trigger or the app.
    case stopped
    /// The last healthy Destination was about to fill.
    case outOfSpace = "out_of_space"
    /// No Destination could be written any more.
    case noDestination = "no_destination"
    /// The input moved to a device with a different USB Channel count or sample rate.
    case inputChanged = "input_changed"
}

/// A failure the app caught on purpose (the Show-Safe Promise), reported with an explicit call at each branch. Keeps
/// the error's type, domain and code, never its message: a message can hold a file path, and a path holds Show names.
public struct TelemetryFailure: Equatable, Sendable {
    public enum Area: String, CaseIterable, Sendable {
        case driveWrite = "drive_write"
        case repair
        case moveToDrive = "move_to_drive"
        case deleteShow = "delete_show"
        /// Settings › Send test error (Debug and TestFlight only): proves a report reaches GlitchTip (#1026).
        case test
    }

    public let area: Area
    public let errorType: String
    public let domain: String
    public let code: Int

    public init(area: Area, error: any Error) {
        let nsError = error as NSError
        self.area = area
        errorType = String(describing: type(of: error))
        domain = nsError.domain
        code = nsError.code
    }

    /// The failure Settings › Send test error sends: nothing went wrong, it only checks the path to GlitchTip.
    public static var test: TelemetryFailure { TelemetryFailure(area: .test, error: TestError()) }

    /// What `test` carries, so the report reads "test: TestError ShowRecorder.Telemetry 1".
    public struct TestError: Error, CustomNSError {
        public static var errorDomain: String { "ShowRecorder.Telemetry" }
        public var errorCode: Int { 1 }
        public init() {}
    }

    /// One line for the issue title, e.g. "drive_write: CocoaError NSCocoaErrorDomain 640".
    public var summary: String { "\(area.rawValue): \(errorType) \(domain) \(code)" }
}
