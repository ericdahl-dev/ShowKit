import Foundation

/// The Mixer's model as mixer_link_connected sends it (#97): one of a fixed list of models, in its usual spelling, or
/// `other`. The whole reported string is matched, ignoring case and the spaces and NULs around it, so a Mixer whose
/// model field holds anything else (a name set on the Mixer, or, in defense in depth, a WING reply whose fields were
/// shifted, which the Mixer Link no longer reads since #106) sends `other`. Never `contains`: "Eric's XR18" is `other`.
public struct TelemetryMixerModel: Equatable, Hashable, Sendable {
    public let rawValue: String

    private init(canonical: String) {
        rawValue = canonical
    }

    /// Anything not in the table.
    public static let other = TelemetryMixerModel(canonical: "other")

    /// The model a Mixer reported, through the table: its usual spelling, or `other`.
    public init(reported: String) {
        let key = reported.trimmingCharacters(in: TelemetryText.padding).lowercased()
        self = Self.byCode[key] ?? .other
    }

    /// Every model that can be sent, besides `other`.
    public static var all: [TelemetryMixerModel] { Array(Set(byCode.values)) }

    /// The codes Mixers report, from what the Mixer Link already reads (`MixerFamily.reading(model:)`, the X32 driver's
    /// list and the WING's model codes in `MixerLinkStatusText`), each to its usual spelling; and each usual spelling to
    /// itself. X Air and X32 Mixers report their model in `/xinfo` ("XR18", "X32RACK"); a WING reports a code
    /// ("ngc-full" is the full-size desk; "wing-bk" reads as a WING, as the Link's status shows it).
    private static let byCode: [String: TelemetryMixerModel] = {
        let table: [(codes: [String], canonical: String)] = [
            // X Air (and Midas M Air), on /xinfo port 10024.
            (["XR18"], "XR18"), (["XR16"], "XR16"), (["XR12"], "XR12"), (["MR18"], "MR18"), (["MR12"], "MR12"),
            (["X18"], "X18"),
            // X32 and M32, on /xinfo port 10023.
            (["X32"], "X32"), (["X32RACK"], "X32 Rack"), (["X32C"], "X32 Compact"), (["X32P"], "X32 Producer"),
            (["M32"], "M32"), (["M32R"], "M32R"), (["M32C"], "M32C"),
            // WING, by its model code.
            (["ngc-full", "wing-bk"], "WING"), (["wing-rack"], "WING Rack"), (["wing-compact"], "WING Compact"),
        ]
        var byCode: [String: TelemetryMixerModel] = [:]
        for (codes, canonical) in table {
            for code in codes + [canonical] { byCode[code.lowercased()] = TelemetryMixerModel(canonical: canonical) }
        }
        return byCode
    }()
}

/// The Mixer's firmware version as mixer_link_connected sends it (#97): a version number, or `other`. Kept only when
/// it is 1 to 3 groups of 1 to 3 ASCII digits joined by dots, with an optional leading "v" or "V"
/// (`^[Vv]?[0-9]{1,3}(\.[0-9]{1,3}){0,2}$`), so at most 12 characters. Never four groups, so an IPv4 address can't be
/// one. A WING's build string
/// ("1.07.2-40-g1b1b292b:develop") keeps only what comes before its first dash, and only when that alone is a version.
/// Anything else, a name included, is `other`. Digits from other scripts never count.
public struct TelemetryFirmware: Equatable, Hashable, Sendable {
    public let rawValue: String

    private init(kept: String) {
        rawValue = kept
    }

    /// Anything that isn't a version number.
    public static let other = TelemetryFirmware(kept: "other")

    /// The firmware a Mixer reported: its version number, or `other`.
    public init(reported: String) {
        let trimmed = reported.trimmingCharacters(in: TelemetryText.padding)
        // Split at the first dash only: the head alone must be a version. Never the longest numeric prefix, which a
        // shifted WING field ("123,3.1.1", a serial's digits first) would turn into a number from the serial.
        // Defense in depth: since #106 the Mixer Link reads a WING's reply from both ends, so a comma in its name
        // can't shift it.
        let head = String(trimmed.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        self = Self.isVersion(head) ? TelemetryFirmware(kept: head) : .other
    }

    /// `^[Vv]?[0-9]{1,3}(\.[0-9]{1,3}){0,2}$`, on Unicode scalars, so only ASCII digits match.
    static func isVersion(_ text: String) -> Bool {
        var scalars = Substring(text).unicodeScalars[...]
        if let first = scalars.first, first == "v" || first == "V" { scalars = scalars.dropFirst() }
        let groups = scalars.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(groups.count) else { return false }
        return groups.allSatisfy { group in
            (1...3).contains(group.count) && group.allSatisfy { ("0"..."9").contains($0) }
        }
    }
}

enum TelemetryText {
    /// What is trimmed from a reported field: ASCII spaces, tabs and line breaks, and the NULs that pad OSC strings.
    /// Spelled out, not `.whitespacesAndNewlines`, which differs between Apple's Foundation and Linux's (Linux's
    /// counts a zero-width space), so a field is read the same on every platform.
    static let padding = CharacterSet(charactersIn: " \t\r\n\0")
}

/// Why a Mixer Link connect failed, as mixer_link_failed sends it (#97): a closed list, so nothing a problem carries (an
/// address, a host name, a message) is ever sent.
public enum MixerLinkFailureReason: String, CaseIterable, Sendable {
    /// Nothing answered at the address in time.
    case timeout
    /// No Mixer by that name (such as "xr18.local") was found.
    case noMixerFound = "no_mixer_found"
    /// The device refused: the app isn't allowed to use the local network.
    case refused
    /// The Link came up, but on another Mixer family than the Ready USB input's.
    case wrongFamily = "wrong_family"
    /// The device isn't on a network that can reach the Mixer.
    case networkUnavailable = "network_unavailable"
    /// Anything else.
    case other
}

/// The Ready USB audio device as take_started sends it (#97): a fixed token, never the device's name. Made from the name
/// by `TelemetryAudioDevice(audioInterfaceName:)` in MixerLink, next to `MixerFamily(audioInterfaceName:)`: a name not
/// on its list, a renamed device included, is `other`.
public enum TelemetryAudioDevice: String, CaseIterable, Sendable {
    // The Mixers MixerFamily reads, by the name their USB audio has.
    case xr18, mr18, xUSB = "x_usb", xLive = "x_live", dn32USB = "dn32_usb", dn32Live = "dn32_live", x32, m32, wing
    // Common interfaces and DJ mixers.
    case pioneerDJM = "pioneer_djm", focusrite, behringerUMC = "behringer_umc", audient, motu
    /// The device's own microphone.
    case builtIn = "built_in"
    /// ShowRecorder's Demo signal.
    case demo
    /// Any other name.
    case other
}

/// A Mixer Link feature, as mixer_feature_used sends it (#97): a closed list. Sent once per feature per app session,
/// through `MixerSession.featureUsed(_:)`.
public enum MixerFeature: String, CaseIterable, Sendable {
    /// Channel names read from the Mixer (sent by `MixerSession`).
    case channelNames = "channel_names"
    /// Auto-gain moved a preamp (sent by the app).
    case autoGain = "auto_gain"
    /// Auto-gain's Undo (sent by the app).
    case autoGainUndo = "auto_gain_undo"
    /// The USB routing check (sent by the app).
    case routingCheck = "routing_check"
    /// A Marker placed on a Mixer scene change (sent by the app).
    case sceneMarker = "scene_marker"
    /// The check for another Mixer of the same family on the network (#1018), when it asks the network (sent by
    /// `MixerSession`).
    case sameFamilyCheck = "same_family_check"
}
