/// The microphone permission as the platform reports it (#71): `AVAudioApplication.recordPermission` on iOS and the Mac.
/// Kept apart from AVFAudio so the decision below is tested on every platform.
public enum MicrophonePermission: Sendable, Equatable {
    case granted
    case denied
    /// The person hasn't been asked yet: the first run.
    case undetermined

    /// Goes on when the microphone may be used, asking first when the person hasn't been asked. Throws
    /// `microphoneDenied` when they said no, before or now, so the route check reports the permission rather than
    /// recording silence while the system prompt is up.
    /// - Parameter ask: shows the system prompt and says whether the person said yes. Called only when undetermined.
    public func require(ask: () async -> Bool) async throws(RouteProblem) {
        switch self {
        case .granted: return
        case .denied: throw .microphoneDenied
        case .undetermined:
            guard await ask() else { throw .microphoneDenied }
        }
    }
}
