#if canImport(Network)
import MixerLink

/// The in-memory Mixer at the driver seam (#27): what `XAirDriver` and `X32Driver` are to a real Mixer, these are to
/// an `InMemoryMixer`, so `DetectingMixerDriver` and the Input Switch module's driver adapter run over it with no
/// socket. Like the real drivers, the X-Air one has USB trims and the X32 one has none.
struct InMemoryXAirDriver: MixerDriver, USBReturnControl, USBTrimControl {
    let mixer: InMemoryMixer
    var model = "XR18"

    func identify() async throws(MixerLinkProblem) -> MixerIdentity { try await mixer.identity(model: model) }
    func capabilities(for identity: MixerIdentity) -> MixerCapabilities { MixerCapabilities(usbChannelCount: 18, nameableUSBChannelCount: 16) }
    func sources(usbChannelCount: Int) async throws(MixerLinkProblem) -> [Source] { [] }
    func renewLiveUpdates() async throws(MixerLinkProblem) {}
    func sourceChanges() -> AsyncStream<SourceChange> { AsyncStream { $0.finish() } }

    func usbReturns() async throws(MixerLinkProblem) -> USBReturnRouting { try await mixer.linkReturns() }
    func setUSBReturns(_ routing: USBReturnRouting) async { await mixer.setUSBReturns(routing) }
    func usbTrims() async throws(MixerLinkProblem) -> USBReturnTrims { try await mixer.linkTrims() }
    func setUSBTrims(_ trims: USBReturnTrims) async { await mixer.setUSBTrims(trims) }
}

struct InMemoryX32Driver: MixerDriver, USBReturnControl {
    let mixer: InMemoryMixer
    var model = "X32"

    func identify() async throws(MixerLinkProblem) -> MixerIdentity { try await mixer.identity(model: model) }
    func capabilities(for identity: MixerIdentity) -> MixerCapabilities { MixerCapabilities(usbChannelCount: 32, nameableUSBChannelCount: 32) }
    func sources(usbChannelCount: Int) async throws(MixerLinkProblem) -> [Source] { [] }
    func renewLiveUpdates() async throws(MixerLinkProblem) {}
    func sourceChanges() -> AsyncStream<SourceChange> { AsyncStream { $0.finish() } }

    func usbReturns() async throws(MixerLinkProblem) -> USBReturnRouting { try await mixer.linkReturns() }
    func setUSBReturns(_ routing: USBReturnRouting) async { await mixer.setUSBReturns(routing) }
}

extension InMemoryMixer {
    /// The Mixer's answer to "who are you", or what happened in the Mixer Link's terms when it doesn't answer.
    func identity(model: String) async throws(MixerLinkProblem) -> MixerIdentity {
        do throws(InputSwitchProblem) {
            _ = try await capabilities()
        } catch {
            throw error.asLinkProblem
        }
        return MixerIdentity(networkName: "In memory", model: model, firmware: "0")
    }

    func linkReturns() async throws(MixerLinkProblem) -> USBReturnRouting {
        do throws(InputSwitchProblem) {
            return try await usbReturns()
        } catch {
            throw error.asLinkProblem
        }
    }

    func linkTrims() async throws(MixerLinkProblem) -> USBReturnTrims {
        do throws(InputSwitchProblem) {
            return try await usbTrims()
        } catch {
            throw error.asLinkProblem
        }
    }
}

extension InputSwitchProblem {
    /// What the Mixer Link would have thrown for this, for a fake driver to throw.
    var asLinkProblem: MixerLinkProblem {
        switch self {
        case .noReply: .noReply(host: "in-memory")
        case .networkUnreachable: .networkUnreachable
        case .localNetworkDenied: .localNetworkDenied
        case .invalidAddress: .invalidAddress("in-memory")
        case .hostNotFound: .hostNotFound("in-memory")
        case .cantConnect(let port, let code): .cantConnect(host: "in-memory", port: port, code: code)
        case .notSwitchable: .other("not switchable")
        case .other(let text): .other(text)
        }
    }
}
#endif
