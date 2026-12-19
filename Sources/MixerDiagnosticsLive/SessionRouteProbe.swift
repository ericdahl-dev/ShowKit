#if os(iOS)
import AudioIO
import AVFAudio
import MixerDiagnostics
import Synchronization

/// The audio session Mixer Check runs in on iOS (#71): play and record, in measurement mode, so iOS applies no gain
/// control or voice processing, and with no options: never `.defaultToSpeaker`, never Bluetooth (HFP or A2DP), so the
/// route is the USB interface's both ways.
public enum MixerCheckAudioSession {
    /// The plan `SessionAudioDevice.current` takes for it: output on, Bluetooth and the speaker off, and no preferred
    /// input asked for.
    public static let plan = AudioSessionPlan(
        playsOutput: true, allowsBluetoothOutput: false, allowsBluetoothInput: false, defaultToSpeaker: false, pinsPreferredInput: false)

    /// Sets the category and activates the session.
    public static func activate() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .measurement, options: [])
        try session.setActive(true)
    }

    /// Throws `microphoneDenied` when the person said no to the microphone, asking first when they haven't been asked.
    static func requireMicrophone() async throws(RouteProblem) {
        switch AVAudioApplication.shared.recordPermission {
        case .denied: throw .microphoneDenied
        case .granted: return
        default:
            guard await AVAudioApplication.requestRecordPermission() else { throw .microphoneDenied }
        }
    }
}

/// The USB audio route on iOS (#71), from the shared audio session.
///
/// `route()` sets up the session (`MixerCheckAudioSession`) and reads the current route: the input port's name and
/// type (`isUSB` is port type `.usbAudio`), the channel counts and the current rate. iOS doesn't list the rates a route
/// offers, so `advertisedRates` is nil and every rate is tried. `trial` asks for the rate as the session's preferred
/// rate, reactivates the session and reads back the rate and the route; `restore` puts back the preferred rate the
/// session had before the first trial.
public final class SessionRouteProbe: AudioRouteProbe {
    /// The session's preferred rate before the first trial; 0 means it had none.
    private let originalPreferredRate = Mutex<Double?>(nil)

    public init() {}

    public func route() async throws(RouteProblem) -> USBAudioFacts? {
        try await MixerCheckAudioSession.requireMicrophone()
        do {
            try MixerCheckAudioSession.activate()
        } catch {
            throw .sessionFailed
        }
        let session = AVAudioSession.sharedInstance()
        guard let input = session.currentRoute.inputs.first else { return nil }
        return USBAudioFacts(
            name: input.portName, isUSB: input.portType == .usbAudio, portType: input.portType.rawValue,
            inputChannels: session.inputNumberOfChannels, maximumInputChannels: session.maximumInputNumberOfChannels,
            outputChannels: session.outputNumberOfChannels, sampleRate: session.sampleRate, advertisedRates: nil,
            mixerFamily: MixerFamilyCode(audioInterfaceName: input.portName))
    }

    public func trial(sampleRate: Double) async throws(RouteProblem) -> RateTrial {
        let session = AVAudioSession.sharedInstance()
        guard let before = session.currentRoute.inputs.first else { throw .noRoute }
        let preferred = session.preferredSampleRate
        originalPreferredRate.withLock { if $0 == nil { $0 = preferred } }
        do {
            try session.setPreferredSampleRate(sampleRate)
        } catch {
            throw .rateRejected
        }
        do {
            try session.setActive(true)
        } catch {
            throw .sessionFailed
        }
        guard let after = session.currentRoute.inputs.first, after.uid == before.uid else { throw .routeChanged }
        return RateTrial(requested: sampleRate, actual: session.sampleRate)
    }

    /// Puts back the preferred rate from before the first trial (or `sampleRate`, when the session had none) and
    /// reactivates the session.
    public func restore(sampleRate: Double) async {
        let session = AVAudioSession.sharedInstance()
        let original = originalPreferredRate.withLock { $0 } ?? 0
        try? session.setPreferredSampleRate(original > 0 ? original : sampleRate)
        try? session.setActive(true)
    }
}
#endif
