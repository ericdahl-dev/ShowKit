#if os(iOS) || os(macOS)
import AudioIO
import AVFAudio
import CoreAudioIO
import Darwin
import MixerDiagnostics

/// The audio devices Mixer Check's USB checks run on (#71): the input `SignalCapture` listens to and the output
/// `ToneSweep` plays to, over CoreAudioIO's `SessionAudioDevice` (iOS), `CoreAudioDevice` (macOS) and
/// `EngineOutputDevice`.
///
/// These are nonisolated, and they build no audio handlers: `SignalCapture` and `ToneRenderer` make their own in
/// nonisolated static functions (a handler made in @MainActor code traps on the audio thread). Call them from any
/// context, but pass the handlers from those types, never a closure written in a view or a @MainActor model.
public enum LiveAudioDevices {
    /// Host-time ticks per second on this device, for `SignalCapture` (`mach_timebase_info`): 24 MHz on Apple silicon.
    /// The timebase is always readable on Apple platforms; if it weren't, this would fall back to nanoseconds.
    public static var hostTicksPerSecond: Double {
        var timebase = mach_timebase_info_data_t()
        guard mach_timebase_info(&timebase) == KERN_SUCCESS,
              let ticks = SignalCapture.hostTicksPerSecond(timebaseNumerator: timebase.numer, denominator: timebase.denom)
        else { return 1e9 }
        return ticks
    }

    /// The microphone permission as it stands, on iOS and the Mac. A case AVFAudio adds later counts as not asked yet.
    static var microphonePermission: MicrophonePermission {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: .granted
        case .denied: .denied
        default: .undetermined
        }
    }

    /// Throws `microphoneDenied` when the person said no to the microphone, asking first when they haven't been asked
    /// (`AVAudioApplication.requestRecordPermission`, on iOS and on macOS 14 and later). The route check calls this
    /// before anything is captured, on both platforms.
    static func requireMicrophone() async throws(RouteProblem) {
        try await microphonePermission.require { await AVAudioApplication.requestRecordPermission() }
    }

    /// Throws `microphoneDenied` when the person said no to the microphone. Doesn't ask: the route check asks first.
    static func requireMicrophoneNotDenied() throws(RouteProblem) {
        if microphonePermission == .denied { throw .microphoneDenied }
    }

    #if os(iOS)
    /// The current route's input, in Mixer Check's session (`MixerCheckAudioSession.plan`: play and record, no
    /// Bluetooth, never the speaker). Asks for no sample rate, so the rate the rate check restored stays.
    public static func inputDevice() throws(RouteProblem) -> SessionAudioDevice {
        try requireMicrophoneNotDenied()
        let device: SessionAudioDevice
        do {
            device = try SessionAudioDevice.current(preferredInputUID: nil, sampleRate: nil, plan: MixerCheckAudioSession.plan)
        } catch {
            throw .sessionFailed
        }
        guard device.inputChannelCount > 0 else { throw .noRoute }
        return device
    }

    /// The current route's output, in Mixer Check's session, for the tone sweep.
    public static func outputDevice() throws(RouteProblem) -> EngineOutputDevice {
        do {
            try MixerCheckAudioSession.activate()
        } catch {
            throw .sessionFailed
        }
        let name = AVAudioSession.sharedInstance().currentRoute.outputs.first?.portName ?? "Audio output"
        do {
            return try EngineOutputDevice(name: name)
        } catch {
            // The route is there but the engine wouldn't start on it, as on the Mac.
            throw .sessionFailed
        }
    }
    #else
    /// The interface with this UID, or the default input device, as Core Audio has it now.
    public static func inputDevice(uid: String? = nil) throws(RouteProblem) -> CoreAudioDevice {
        try requireMicrophoneNotDenied()
        let devices = CoreAudioDevice.inputDevices()
        let found = if let uid {
            devices.first { $0.uid == uid }
        } else {
            CoreAudioDevice.defaultInputDeviceID().flatMap { id in devices.first { $0.id == id } }
        }
        guard let found else { throw .noRoute }
        return found
    }

    /// The output of the same interface, for the tone sweep: a Mixer's USB returns are the outputs of the device it
    /// records from.
    public static func outputDevice(for input: CoreAudioDevice) throws(RouteProblem) -> EngineOutputDevice {
        guard input.outputChannelCount > 0 else { throw .noRoute }
        do {
            return try EngineOutputDevice(name: input.name, deviceID: input.id)
        } catch {
            throw .sessionFailed
        }
    }
    #endif
}
#endif
