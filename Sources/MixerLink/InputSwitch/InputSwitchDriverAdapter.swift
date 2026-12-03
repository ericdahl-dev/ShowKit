#if canImport(Network)
/// The Mixer Link's drivers under the Input Switch module's seam (#27): a real Mixer on the network. It finds which
/// family answers at the address with `DetectingMixerDriver`, says what that family's inputs can do, and hands reads
/// and writes to that family's driver. Nothing about a family is decided here but its capabilities.
///
/// Only an XR18 has run under these drivers on real hardware; the X32 and M32 path is checked against fakes only.
public struct InputSwitchDriverAdapter: InputSwitchMixer {
    private let driver: DetectingMixerDriver

    /// Over a detecting driver made elsewhere.
    public init(driver: DetectingMixerDriver) {
        self.driver = driver
    }

    /// The Mixer at `endpoint`, whichever of `families` answers there, each asked on its own port.
    public init(endpoint: MixerEndpoint, families: [MixerFamily] = MixerFamily.allCases, timeout: Duration = .seconds(1.5)) {
        self.init(endpoint: endpoint, families: families, timeout: timeout) { $0.makeDriver(endpoint: $1, timeout: $2) }
    }

    /// `makeDriver` builds a family's driver; a test passes its own.
    init(endpoint: MixerEndpoint, families: [MixerFamily], timeout: Duration,
         makeDriver: @escaping @Sendable (MixerFamily, MixerEndpoint, Duration) -> any MixerDriver) {
        let every = DetectingMixerDriver.candidates(for: endpoint)
        let asked = every.filter { families.contains($0.family) }
        driver = DetectingMixerDriver(host: endpoint.host, candidates: asked.isEmpty ? every : asked, timeout: timeout, makeDriver: makeDriver)
    }

    public func capabilities() async throws(InputSwitchProblem) -> InputSwitchCapabilities {
        if driver.family == nil {
            do throws(MixerLinkProblem) {
                _ = try await driver.identify()
            } catch {
                throw InputSwitchProblem(error)
            }
        }
        guard let capabilities = driver.family?.inputSwitch else { throw .notSwitchable }
        return capabilities
    }

    public func usbReturns() async throws(InputSwitchProblem) -> USBReturnRouting {
        // First, so a Mixer whose inputs can't be switched says so as a case, not as the driver's worded error.
        _ = try await capabilities()
        do throws(MixerLinkProblem) {
            return try await driver.usbReturns()
        } catch {
            throw InputSwitchProblem(error)
        }
    }

    public func setUSBReturns(_ routing: USBReturnRouting) async {
        await driver.setUSBReturns(routing)
    }

    public func usbTrims() async throws(InputSwitchProblem) -> USBReturnTrims {
        do throws(MixerLinkProblem) {
            return try await driver.usbTrims()
        } catch {
            throw InputSwitchProblem(error)
        }
    }

    public func setUSBTrims(_ trims: USBReturnTrims) async {
        await driver.setUSBTrims(trims)
    }
}

extension InputSwitchProblem {
    /// What happened, from a Mixer Link problem, without its message: that names ShowRecorder, and each app words
    /// its own (#41). The gain problems can't come from switching inputs; they are kept as `other`.
    public init(_ problem: MixerLinkProblem) {
        switch problem {
        case .noReply: self = .noReply
        case .networkUnreachable: self = .networkUnreachable
        case .localNetworkDenied: self = .localNetworkDenied
        case .invalidAddress: self = .invalidAddress
        case .hostNotFound: self = .hostNotFound
        case .cantConnect(_, let port, let code): self = .cantConnect(port: port, code: code)
        case .other(let description): self = .other(description)
        case .noPreamp, .fedFromUSB, .gainMoveInterrupted, .gainMovedSinceStep: self = .other("gain")
        }
    }
}

extension InputSwitch {
    /// For a real Mixer on the network: the Mixer at `host` is found and talked to with the Mixer Link's drivers.
    ///
    /// Where the app doesn't offer switching in blocks (`switchesBlocks`), only an X-Air is asked, on its own port,
    /// so an X32 or M32 at that address is never touched. A record with blocks that still waits for its Restore is
    /// asked of whichever family answers, offered or not.
    public convenience init(host: String?, store: any InputSwitchStore, port: UInt16 = MixerEndpoint.defaultPort,
                            attempts: Int = 3, pause: Duration = .milliseconds(150), timeout: Duration = .seconds(1.5)) {
        self.init(host: host, store: store, attempts: attempts, pause: pause,
                  mixerAsking: Self.drivers(port: port, timeout: timeout) { $0.makeDriver(endpoint: $1, timeout: $2) })
    }

    /// The adapter for the Mixer at an address, over drivers from `makeDriver`; a test passes its own.
    static func drivers(
        port: UInt16, timeout: Duration, makeDriver: @escaping @Sendable (MixerFamily, MixerEndpoint, Duration) -> any MixerDriver
    ) -> (String, Bool) -> any InputSwitchMixer {
        { host, asksForBlocks in
            InputSwitchDriverAdapter(endpoint: MixerEndpoint(host: host, port: port),
                                     families: asksForBlocks ? MixerFamily.allCases : [.xAir], timeout: timeout, makeDriver: makeDriver)
        }
    }
}
#endif
