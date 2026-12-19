// The USB device check (#71): what the audio route is, as plain values the report holds. The live probe fills it from
// the audio session on iOS and from Core Audio on the Mac; these types need neither.

/// The family of a Mixer, as Mixer Check's report names it. MixerLink's own `MixerFamily` is not Codable and is left
/// out of Linux builds, so the diagnostics keep this small copy; the Apple module maps one to the other.
public enum MixerFamilyCode: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    /// XR18, MR18 (and the XR12 and XR16). Seen over USB as "X18/XR18".
    case xAir
    /// X32 and M32 with a USB card ("X-USB", "X-LIVE", "DN32-USB", "DN32-LIVE").
    case x32
    /// Behringer WING. Named from the USB device name only; Mixer Check never probes for one.
    case wing
    /// A Mixer of another family. The live adapters (plan PR 5) map the MixerLink families that the diagnostics don't
    /// model into this case, so a Mixer from any family still has a code in the report.
    case other

    /// The family a USB audio device's name points to, as MixerLink reads interface names; nil when the name points to
    /// none (an ordinary audio interface, or a Mixer this doesn't know).
    public init?(usbDeviceName name: String) {
        let name = name.uppercased()
        if ["XR18", "MR18", "X18"].contains(where: name.contains) {
            self = .xAir
        } else if ["X-USB", "X-LIVE", "X32", "M32", "DN32"].contains(where: name.contains) {
            self = .x32
        } else if name.contains("WING") {
            self = .wing
        } else {
            return nil
        }
    }
}

/// The current audio route, as the USB device check reads it.
public struct USBAudioFacts: Sendable, Equatable, Codable {
    /// The interface's name, such as "X18/XR18".
    public var name: String
    /// Whether the route's input is a USB audio device (on iOS, port type `usbAudio`).
    public var isUSB: Bool
    /// The platform's name for the input port's type, such as "USBAudio" on iOS; nil where there is none.
    public var portType: String?
    /// Input channels the route gives now.
    public var inputChannels: Int
    /// The most input channels the route can give (iOS `maximumInputNumberOfChannels`); nil where unknown.
    public var maximumInputChannels: Int?
    public var outputChannels: Int
    /// The rate the route runs at now, in hertz.
    public var sampleRate: Double
    /// The rates the device says it offers (Core Audio on the Mac); nil where the platform doesn't say (iOS).
    public var advertisedRates: [Double]?
    /// The Mixer family the name points to; nil for an ordinary interface.
    public var mixerFamily: MixerFamilyCode?

    public init(name: String, isUSB: Bool, portType: String? = nil, inputChannels: Int, maximumInputChannels: Int? = nil,
                outputChannels: Int, sampleRate: Double, advertisedRates: [Double]? = nil, mixerFamily: MixerFamilyCode? = nil) {
        self.name = name
        self.isUSB = isUSB
        self.portType = portType
        self.inputChannels = inputChannels
        self.maximumInputChannels = maximumInputChannels
        self.outputChannels = outputChannels
        self.sampleRate = sampleRate
        self.advertisedRates = advertisedRates
        self.mixerFamily = mixerFamily
    }

    /// The advertised rates from a device's list in whole hertz (Core Audio's, through `CoreAudioDevice`), lowest first
    /// and each once. Nil when the list holds no rate above 0: a device that couldn't be asked has unknown rates, not
    /// none, so the rate check still tries them rather than noting every one as not offered.
    public static func advertisedRates(wholeHertz rates: [Int]) -> [Double]? {
        let positive = Set(rates.filter { $0 > 0 })
        return positive.isEmpty ? nil : positive.sorted().map(Double.init)
    }
}

/// Why the audio route couldn't be read or changed. The raw value is the reason code the report and the app use.
public enum RouteProblem: String, Error, Sendable, Equatable, Hashable, Codable, CaseIterable {
    /// No audio route at all (nothing plugged in, or no input).
    case noRoute
    /// The person said no to the microphone, so no input can be read.
    case microphoneDenied
    /// The audio session or device refused to start or to take the setting.
    case sessionFailed
    /// The device refused the rate asked for, with an error.
    case rateRejected
    /// The route changed (unplugged, or another device took over) while it was being checked.
    case routeChanged
    case other
}
