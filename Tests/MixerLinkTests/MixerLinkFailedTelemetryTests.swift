#if canImport(Network)
import AutoGain
import Foundation
import MixerLink
import Telemetry
import Testing

/// mixer_link_failed (#97): sent once per failed connect attempt chain, never once per retry.
///
/// A chain is every connect to one address, from the first until the Link comes up on it or a connect goes to another
/// address. Within it, the connect's own busy-port retries, its keep-trying loop, `retry()` and Connect pressed again
/// all belong to the chain, so the first failure is sent and the rest aren't. A Link that was up and drops is not a
/// failed connect; a connect after the Link came up starts a new chain.
@MainActor
@Suite("Mixer Link failed telemetry")
struct MixerLinkFailedSessionTests {
    func session(_ driver: FakeMixerDriver, family: MixerFamily = .xAir,
                 sent: @escaping (TelemetryEvent) -> Void) -> MixerSession {
        let link = MixerLinkController(renewEvery: .milliseconds(10), retryDelay: .milliseconds(1), makeDriver: { _, _ in driver })
        let store = UserDefaults(suiteName: "MixerLinkFailedSessionTests-\(UUID().uuidString)")!
        store.set("10.0.0.20", forKey: "mixerAddress")
        let session = MixerSession(link: link, store: store, network: { nil })
        session.sendEvent = sent
        return session
    }

    static func failed(_ reason: MixerLinkFailureReason) -> TelemetryEvent { .mixerLinkFailed(reason: reason) }

    /// Only the mixer_link_failed events.
    static func failures(_ sent: [TelemetryEvent]) -> [TelemetryEvent] {
        sent.filter { if case .mixerLinkFailed = $0 { true } else { false } }
    }

    @Test("A connect nothing answers sends mixer_link_failed once, with timeout")
    func timeout() async {
        var state = FakeMixerDriver.State()
        state.problem = .noReply(host: "10.0.0.20")
        var sent: [TelemetryEvent] = []
        let session = session(FakeMixerDriver(state)) { sent.append($0) }
        await session.ready(interfaceName: "X18/XR18", usbChannelCount: 18)
        #expect(sent == [Self.failed(.timeout)])
        #expect(sent.first?.properties == ["reason": .string("timeout")])
    }

    @Test("The Link's own keep-trying loop, retry() and Connect pressed again on the same address send nothing more")
    func oncePerChain() async {
        let driver: FakeMixerDriver = {
            var state = FakeMixerDriver.State()
            state.problem = .networkUnreachable
            return FakeMixerDriver(state)
        }()
        var sent: [TelemetryEvent] = []
        let session = session(driver) { sent.append($0) }
        await session.ready(interfaceName: "XR18", usbChannelCount: 18)
        // The keep-trying loop asks again every 10 ms.
        let identifies = driver.state.withLock { $0.identifies }
        #expect(await eventually { driver.state.withLock { $0.identifies } >= identifies + 3 })
        await session.retry()
        await session.retry()
        await session.connect()
        await session.connect()
        #expect(sent == [Self.failed(.networkUnavailable)])
    }

    @Test("A busy port the connect tries again before giving up is one chain: nothing is sent when it then links")
    func busyPortRetries() async {
        var state = FakeMixerDriver.State()
        state.failsIdentify = [.cantConnect(host: "10.0.0.20", port: 10024, code: Int(EADDRINUSE))]
        var sent: [TelemetryEvent] = []
        let session = session(FakeMixerDriver(state)) { sent.append($0) }
        await session.ready(interfaceName: "XR18", usbChannelCount: 18)
        #expect(Self.failures(sent).isEmpty)
        #expect(sent.count == 1, "only mixer_link_connected")
    }

    @Test("A Link that comes up ends the chain: a failed connect after it is a new chain, and is sent")
    func newChainAfterSuccess() async {
        let driver = FakeMixerDriver()
        driver.state.withLock { $0.problem = .noReply(host: "10.0.0.20") }
        var sent: [TelemetryEvent] = []
        let session = session(driver) { sent.append($0) }
        await session.ready(interfaceName: "XR18", usbChannelCount: 18)
        driver.state.withLock { $0.problem = nil }
        await session.connect()
        #expect(session.identity != nil)
        driver.state.withLock { $0.problem = .localNetworkDenied }
        await session.connect()
        #expect(Self.failures(sent) == [Self.failed(.timeout), Self.failed(.refused)])
    }

    @Test("A connect to another address is a new chain")
    func newChainOnNewAddress() async {
        var state = FakeMixerDriver.State()
        state.problem = .noReply(host: "10.0.0.20")
        var sent: [TelemetryEvent] = []
        let session = session(FakeMixerDriver(state)) { sent.append($0) }
        await session.ready(interfaceName: "XR18", usbChannelCount: 18)
        session.address = "10.0.0.21"
        await session.connect()
        await session.connect()
        #expect(sent == [Self.failed(.timeout), Self.failed(.timeout)])
    }

    @Test("An address that isn't one is sent as other, and never the address")
    func invalidAddress() async {
        var sent: [TelemetryEvent] = []
        let session = session(FakeMixerDriver()) { sent.append($0) }
        session.address = "Eric's mixer"
        await session.ready(interfaceName: "XR18", usbChannelCount: 18)
        await session.connect()
        #expect(sent == [Self.failed(.other)])
    }

    @Test("A Link that was up and drops is not a failed connect")
    func dropIsNotAFailure() async {
        let driver = FakeMixerDriver()
        var sent: [TelemetryEvent] = []
        let session = session(driver) { sent.append($0) }
        await session.ready(interfaceName: "XR18", usbChannelCount: 18)
        driver.state.withLock { $0.problem = .networkUnreachable }
        #expect(await eventually { session.status == .down(.networkUnreachable) })
        #expect(Self.failures(sent).isEmpty)
    }

    @Test("A Link that comes up on another Mixer family than the Ready one is sent as wrong_family, once")
    func wrongFamily() async {
        var state = FakeMixerDriver.State()
        state.identity = MixerIdentity(networkName: "FOH", model: "X32", firmware: "4.06")
        let driver = FakeMixerDriver(state)
        var sent: [TelemetryEvent] = []
        let session = session(driver) { sent.append($0) }
        await session.ready(interfaceName: "X18/XR18", usbChannelCount: 18)
        #expect(session.otherMixerLinked != nil)
        await session.connect()
        #expect(Self.failures(sent) == [Self.failed(.wrongFamily)])
        #expect(sent.contains { if case .mixerLinkConnected = $0 { true } else { false } }, "the Link itself did come up")
    }

    // MARK: Templates (#33): the saved address, then the Mixer by name

    /// A session whose Mixer at the saved address 10.0.0.20 answers as `saved`, and whose other hosts answer as
    /// `elsewhere`; Find Mixers finds `found`.
    func templateSession(saved: FakeMixerDriver, elsewhere: FakeMixerDriver, found: [FoundMixer],
                         sent: @escaping (TelemetryEvent) -> Void) -> MixerSession {
        let link = MixerLinkController(renewEvery: .seconds(60), retryDelay: .milliseconds(1),
                                       makeDriver: { endpoint, _ in endpoint.host == "10.0.0.20" ? saved : elsewhere })
        let store = UserDefaults(suiteName: "MixerLinkFailedSessionTests-\(UUID().uuidString)")!
        let session = MixerSession(link: link, store: store,
                                   network: { ScanRange(address: "10.0.0.2", netmask: "255.255.255.0") },
                                   scan: { _ in found })
        session.sendEvent = sent
        return session
    }

    nonisolated static let fohAt30 = [
        FoundMixer(host: "10.0.0.30", identity: MixerIdentity(networkName: "FOH", model: "XR18", firmware: "1.22")),
    ]

    static func answering(_ problem: MixerLinkProblem?) -> FakeMixerDriver {
        var state = FakeMixerDriver.State()
        state.problem = problem
        return FakeMixerDriver(state)
    }

    @Test("A Template whose saved address times out but whose Mixer is found by name and links sends no failure")
    func templateFoundByName() async {
        var sent: [TelemetryEvent] = []
        let session = templateSession(saved: Self.answering(.noReply(host: "10.0.0.20")), elsewhere: Self.answering(nil),
                                      found: Self.fohAt30) { sent.append($0) }
        await session.ready(interfaceName: "XR18", usbChannelCount: 18)
        await session.follow(mixerAt: "10.0.0.20", named: "FOH")
        #expect(session.identity != nil)
        #expect(Self.failures(sent).isEmpty)
    }

    @Test("A Template whose saved address times out and whose Mixer the name search can't find sends one failure")
    func templateNotFound() async {
        var sent: [TelemetryEvent] = []
        let session = templateSession(saved: Self.answering(.noReply(host: "10.0.0.20")), elsewhere: Self.answering(nil),
                                      found: []) { sent.append($0) }
        await session.ready(interfaceName: "XR18", usbChannelCount: 18)
        await session.follow(mixerAt: "10.0.0.20", named: "FOH")
        #expect(Self.failures(sent) == [Self.failed(.timeout)])
    }

    @Test("A Template whose saved address times out and whose Mixer found by name also fails sends one failure, the last")
    func templateBothFail() async {
        var sent: [TelemetryEvent] = []
        let session = templateSession(saved: Self.answering(.noReply(host: "10.0.0.20")),
                                      elsewhere: Self.answering(.networkUnreachable), found: Self.fohAt30) { sent.append($0) }
        await session.ready(interfaceName: "XR18", usbChannelCount: 18)
        await session.follow(mixerAt: "10.0.0.20", named: "FOH")
        #expect(Self.failures(sent) == [Self.failed(.networkUnavailable)])
    }

    @Test("A new Ready USB device starts a new chain: a failure at the same host counts again")
    func newChainOnNewDevice() async {
        var state = FakeMixerDriver.State()
        state.problem = .noReply(host: "10.0.0.20")
        var sent: [TelemetryEvent] = []
        let session = session(FakeMixerDriver(state)) { sent.append($0) }
        await session.ready(interfaceName: "XR18", usbChannelCount: 18)
        await session.connect()
        await session.ready(interfaceName: "X-USB", usbChannelCount: 32)
        await session.connect()
        #expect(sent == [Self.failed(.timeout), Self.failed(.timeout)])
    }

    @Test("Each problem a connect can end on is sent as its reason; the problem's host, code or message never is",
          arguments: [
              (MixerLinkProblem.noReply(host: "10.0.0.20"), MixerLinkFailureReason.timeout),
              (.networkUnreachable, .networkUnavailable),
              (.localNetworkDenied, .refused),
              (.hostNotFound("erics-xr18.local"), .noMixerFound),
              (.invalidAddress("Eric's mixer"), .other),
              (.cantConnect(host: "10.0.0.20", port: 10024, code: 22), .other),
              (.other("Eric's XR18 said no"), .other),
              (.gainMovedSinceStep, .other),
          ])
    func mapping(problem: MixerLinkProblem, reason: MixerLinkFailureReason) {
        #expect(MixerLinkFailureReason(problem) == reason)
    }
}
#endif
