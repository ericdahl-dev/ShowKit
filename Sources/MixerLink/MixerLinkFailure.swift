#if canImport(Network)
import Telemetry

extension MixerLinkFailureReason {
    /// The reason a connect that ended on `problem` is sent with (#97). Only the case counts: its host, port, code or
    /// message never leave here. `OSCUDPClient` already reads a refused port (ECONNREFUSED) as no reply, so `refused`
    /// is the device refusing local network access. `wrongFamily` has no problem of its own: `MixerSession` sends it
    /// when a Link comes up on another family than the Ready one.
    public init(_ problem: MixerLinkProblem) {
        self = switch problem {
        case .noReply: .timeout
        case .networkUnreachable: .networkUnavailable
        case .localNetworkDenied: .refused
        case .hostNotFound: .noMixerFound
        case .invalidAddress, .cantConnect, .other, .noPreamp, .fedFromUSB, .gainMoveInterrupted, .gainMovedSinceStep: .other
        }
    }
}
#endif
