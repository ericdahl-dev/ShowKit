#if canImport(Network)
import Synchronization

/// Finds out which family's Mixer answers at a host and talks to it with that family's driver (#199, #442).
///
/// Every family in the registry (`MixerFamily`) is asked on its own port at once (the X-Air listens on 10024, the X32
/// on 10023), so an X32 costs no timeout on the X-Air's port. The model in the reply picks the driver. The connection
/// that identified the Mixer is the one the Link keeps, so there is one connection per Link (#776); only a Mixer of
/// another family than the port's (an X32 behind a port typed on purpose) gets a driver of its own.
public final class DetectingMixerDriver: MixerDriver {
    /// One family asked on one port.
    public struct Candidate: Equatable, Sendable {
        public var family: MixerFamily
        public var port: UInt16

        public init(family: MixerFamily, port: UInt16) {
            self.family = family
            self.port = port
        }
    }

    private let host: String
    /// The Mixer's endpoint, with the network it was found on (#92), kept for every port asked.
    private let base: MixerEndpoint
    private let candidates: [Candidate]
    private let timeout: Duration
    private let makeDriver: @Sendable (MixerFamily, MixerEndpoint, Duration) -> any MixerDriver
    /// The family and driver of the Mixer that answered, once `identify` has found one.
    private let chosen = Mutex<(family: MixerFamily, driver: any MixerDriver)?>(nil)

    /// `makeDriver` builds a family's driver for an endpoint; a test passes its own to count them. `interfaceName` is
    /// the network the Mixer was found on, if it was (#92).
    public convenience init(
        host: String, interfaceName: String? = nil, candidates: [Candidate], timeout: Duration = .seconds(1.5),
        makeDriver: @escaping @Sendable (MixerFamily, MixerEndpoint, Duration) -> any MixerDriver = { $0.makeDriver(endpoint: $1, timeout: $2) }
    ) {
        self.init(base: MixerEndpoint(host: host, interfaceName: interfaceName), candidates: candidates, timeout: timeout,
                  makeDriver: makeDriver)
    }

    init(base: MixerEndpoint, candidates: [Candidate], timeout: Duration,
         makeDriver: @escaping @Sendable (MixerFamily, MixerEndpoint, Duration) -> any MixerDriver) {
        host = base.host
        self.base = base
        self.candidates = candidates
        self.timeout = timeout
        self.makeDriver = makeDriver
    }

    /// Each port asked as the family that listens there, or the X-Air's way when none does.
    public convenience init(host: String, ports: [UInt16], timeout: Duration = .seconds(1.5)) {
        let candidates = ports.map { port in
            Candidate(family: MixerFamily.allCases.first { $0.probe.port == port } ?? .xAir, port: port)
        }
        self.init(host: host, candidates: candidates, timeout: timeout)
    }

    public convenience init(
        endpoint: MixerEndpoint, timeout: Duration = .seconds(1.5),
        makeDriver: @escaping @Sendable (MixerFamily, MixerEndpoint, Duration) -> any MixerDriver = { $0.makeDriver(endpoint: $1, timeout: $2) }
    ) {
        self.init(base: endpoint, candidates: Self.candidates(for: endpoint), timeout: timeout, makeDriver: makeDriver)
    }

    /// The Mixer's endpoint on `port`, on the network it was found on.
    private func endpoint(port: UInt16) -> MixerEndpoint {
        base.on(port: port)
    }

    /// Every family on its own port, the endpoint's first. A port no family listens on was typed on purpose (a mixer
    /// behind a forwarded port, say), so only it is asked, the X-Air's way.
    public static func candidates(for endpoint: MixerEndpoint) -> [Candidate] {
        let known = MixerFamily.allCases.map { Candidate(family: $0, port: $0.probe.port) }
        guard let given = known.first(where: { $0.port == endpoint.port }) else {
            return [Candidate(family: .xAir, port: endpoint.port)]
        }
        return [given] + known.filter { $0 != given }
    }

    /// The ports `candidates(for:)` asks, in order.
    public static func ports(for endpoint: MixerEndpoint) -> [UInt16] {
        candidates(for: endpoint).map(\.port)
    }

    /// Once a Mixer has been found, asks it again on the same connection, as the Link does when it comes back after
    /// the Mixer went quiet. Probes the ports again only when another kind of Mixer now answers there. The probe that
    /// answers becomes the Link's driver when its family matches the model, so no second connection to the same host and
    /// port is opened (#776); the other probes are dropped.
    public func identify() async throws(MixerLinkProblem) -> MixerIdentity {
        if let (family, driver) = chosen.withLock({ $0 }) {
            let identity = try await driver.identify()
            if MixerFamily.reading(model: identity.model) == family { return identity }
        }
        let found = await withTaskGroup(of: (Candidate, any MixerDriver, Result<MixerIdentity, MixerLinkProblem>).self) { group in
            for candidate in candidates {
                let endpoint = endpoint(port: candidate.port)
                group.addTask { [timeout, makeDriver] in
                    let probe = makeDriver(candidate.family, endpoint, timeout)
                    return (candidate, probe, await Self.identity(of: probe))
                }
            }
            var failures: [UInt16: MixerLinkProblem] = [:]
            for await (candidate, probe, result) in group {
                switch result {
                case .success(let identity):
                    group.cancelAll()
                    return Result<(Candidate, any MixerDriver, MixerIdentity), MixerLinkProblem>.success((candidate, probe, identity))
                case .failure(let problem):
                    failures[candidate.port] = problem
                }
            }
            // The problem on the first candidate port says most about the address the operator typed.
            return .failure(candidates.first.flatMap { failures[$0.port] } ?? .noReply(host: host))
        }
        let (candidate, answeringProbe, identity) = try found.get()
        var probe: (any MixerDriver)? = answeringProbe
        let family = MixerFamily.reading(model: identity.model)
        let driver: any MixerDriver
        if family == candidate.family, let kept = probe {
            driver = kept
        } else {
            // A Mixer of another family than the port's (an X32 behind a port typed on purpose) needs its own driver:
            // let go of the probe first, so its connection isn't open beside the new one.
            probe = nil
            driver = makeDriver(family, endpoint(port: candidate.port), timeout)
        }
        chosen.withLock { $0 = (family, driver) }
        return identity
    }

    /// What one probe says, as a Result. Kept out of the task group's child on purpose: with the typed-throws `do` inside
    /// the child, Release builds (Swift 6.4, swiftlang-6.4.0.34.1) opened the Link to port 0, and the iPhone failed
    /// with EINVAL ("Invalid argument") in TestFlight 1.1.1. Debug was fine.
    /// `DetectingMixerDriverTests` catch it only when run with `swift test -c release`, which CI does.
    @inline(never)
    private static func identity(of probe: any MixerDriver) async -> Result<MixerIdentity, MixerLinkProblem> {
        do throws(MixerLinkProblem) {
            return .success(try await probe.identify())
        } catch {
            return .failure(error)
        }
    }

    public func capabilities(for identity: MixerIdentity) -> MixerCapabilities {
        if let driver = chosen.withLock({ $0?.driver }) { return driver.capabilities(for: identity) }
        return MixerFamily.reading(model: identity.model).makeDriver(endpoint: endpoint(port: MixerEndpoint.defaultPort), timeout: timeout)
            .capabilities(for: identity)
    }

    /// The found Mixer's family's way with names; the same as every other family's until one is found.
    public var channelNameFamily: ChannelNameFamily {
        chosen.withLock { $0?.driver }?.channelNameFamily ?? .other
    }

    /// The found Mixer's gain control, when its driver has one.
    public var gainControl: (any GainControl)? {
        chosen.withLock { $0?.driver }?.gainControl
    }

    public func sources(usbChannelCount: Int) async throws(MixerLinkProblem) -> [Source] {
        try await driver().sources(usbChannelCount: usbChannelCount)
    }

    public func renewLiveUpdates() async throws(MixerLinkProblem) {
        try await driver().renewLiveUpdates()
    }

    public func sourceChanges() -> AsyncStream<SourceChange> {
        chosen.withLock { $0?.driver }?.sourceChanges() ?? AsyncStream { $0.finish() }
    }

    /// The found Mixer's driver; nil until one has been found.
    var foundDriverIfAny: (any MixerDriver)? {
        chosen.withLock { $0?.driver }
    }

    private func driver() throws(MixerLinkProblem) -> any MixerDriver {
        guard let driver = chosen.withLock({ $0?.driver }) else { throw .noReply(host: host) }
        return driver
    }

    /// The family of the Mixer that answered; nil until one has.
    public var family: MixerFamily? {
        chosen.withLock { $0?.family }
    }
}

/// Switching the found Mixer's inputs to USB (SoundcheckPlayer #104), so an app needn't know the family before it
/// asks: an X-Air switches input by input, an X32 or M32 by blocks of 8 (`USBReturnRouting`). Each call goes to the
/// found Mixer's own driver, after finding the Mixer when nothing has yet. A Mixer whose driver can't do it (the WING,
/// or USB trims on an X32) throws on a read and takes no write.
extension DetectingMixerDriver: USBReturnControl, USBTrimControl {
    public func usbReturns() async throws(MixerLinkProblem) -> USBReturnRouting {
        guard let control = try await foundDriver() as? any USBReturnControl else {
            throw .other("This Mixer's inputs can't be switched to USB from here")
        }
        return try await control.usbReturns()
    }

    public func setUSBReturns(_ routing: USBReturnRouting) async {
        guard let control = try? await foundDriver() as? any USBReturnControl else { return }
        await control.setUSBReturns(routing)
    }

    public func usbTrims() async throws(MixerLinkProblem) -> USBReturnTrims {
        guard let control = try await foundDriver() as? any USBTrimControl else {
            throw .other("This Mixer's USB trims can't be set from here")
        }
        return try await control.usbTrims()
    }

    public func setUSBTrims(_ trims: USBReturnTrims) async {
        guard let control = try? await foundDriver() as? any USBTrimControl else { return }
        await control.setUSBTrims(trims)
    }

    /// The found Mixer's driver, finding the Mixer first when nothing has yet.
    func foundDriver() async throws(MixerLinkProblem) -> any MixerDriver {
        if chosen.withLock({ $0 == nil }) { _ = try await identify() }
        return try driver()
    }
}
#endif
