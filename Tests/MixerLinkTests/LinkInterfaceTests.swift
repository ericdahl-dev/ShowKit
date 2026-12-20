#if canImport(Network)
import Foundation
@testable import MixerLink
import Network
import Synchronization
import Testing

/// The Link held to the network the Mixer was found on (#92): with Wi-Fi and USB Ethernet on the same range, a Link
/// that follows the routing table can open on the wrong desk.
@Suite("Mixer Link on the network the Mixer was found on (#92)")
struct LinkInterfaceTests {
    @Test("An endpoint on an interface the system lists requires that interface")
    func listedInterfaceIsRequired() async throws {
        await LinkInterfaces.shared.firstPath(timeout: .seconds(2))
        let name = try #require(LinkInterfaces.shared.names.first, "NWPathMonitor lists no interface on this machine")

        let parameters = MixerEndpoint(host: "10.0.0.20", interfaceName: name).udpParameters()

        #expect(parameters.requiredInterface?.name == name)
    }

    @Test("An endpoint on lo0 requires lo0, when the lookup finds it")
    func endpointInterfaceRequiresIt() async throws {
        // The system-wide path monitor doesn't list lo0 (on the CI Mac it listed only en0), so lo0 comes from a monitor
        // asked for loopback, and is handed to the lookup.
        let loopback = try #require(await Self.loopbackInterface(), "no loopback interface from NWPathMonitor")

        let parameters = MixerEndpoint(host: "127.0.0.1", interfaceName: "lo0").udpParameters { $0 == loopback.name ? loopback : nil }

        #expect(parameters.requiredInterface?.name == "lo0")
    }

    @Test("An interface the system no longer lists (unplugged) leaves the Link unbound rather than failing it")
    func unknownInterfaceFallsBackUnbound() async {
        await LinkInterfaces.shared.firstPath(timeout: .seconds(2))

        #expect(MixerEndpoint(host: "10.0.0.20", interfaceName: "nosuch9").udpParameters().requiredInterface == nil)
    }

    @Test("A typed or remembered address, with no interface, is unbound as before")
    func noInterfaceIsUnbound() {
        #expect(MixerEndpoint(host: "10.0.0.20").udpParameters().requiredInterface == nil)
    }

    @Test("Another port of the same Mixer stays on its network (the WING's OSC port, a detection probe)")
    func otherPortKeepsInterface() {
        let endpoint = MixerEndpoint(host: "10.0.0.20", port: 2222, interfaceName: "en2").on(port: 2223)

        #expect(endpoint == MixerEndpoint(host: "10.0.0.20", port: 2223, interfaceName: "en2"))
    }

    @Test("Detection asks every family's port on the endpoint's network, and the Link keeps it")
    func detectionKeepsInterface() async throws {
        let seen = Seen()
        let detecting = DetectingMixerDriver(endpoint: MixerEndpoint(host: "10.0.0.20", interfaceName: "en2"),
                                             timeout: .seconds(1)) { _, endpoint, _ in
            seen.add(endpoint)
            return FakeMixerDriver()
        }

        _ = try await detecting.identify()

        let endpoints = seen.all
        #expect(endpoints.count >= MixerFamily.allCases.count, "one probe per family, and a driver of its own when another family answers")
        #expect(endpoints.allSatisfy { $0.interfaceName == "en2" }, "\(endpoints)")
    }

    @Test("A Link told a network still links, and says which network it was told (lo0 isn't listed, so here unbound)")
    @MainActor
    func linkOnLoopbackStillLinks() async throws {
        let mixer = try await FakeXAirMixer()
        // As in MixerLinkEndToEndTests: on a busy runner one connect can time out, and the Link keeps trying.
        let link = MixerLinkController(timeout: Loopback.mixedTimeout, renewEvery: .milliseconds(100))

        await link.connect(to: "127.0.0.1:\(mixer.port)", interfaceName: "lo0", usbChannelCount: 0)

        #expect(await eventually(30) { link.identity?.networkName == "FOH-XR18" }, "\(link.status)")
        #expect(link.interfaceName == "lo0")
    }

    /// lo0, from a path monitor asked for loopback; nil if none comes within two seconds.
    static func loopbackInterface() async -> NWInterface? {
        await withCheckedContinuation { continuation in
            let answered = Answered()
            let monitor = NWPathMonitor(requiredInterfaceType: .loopback)
            let queue = DispatchQueue(label: "LinkInterfaceTests.loopback")
            monitor.pathUpdateHandler = { path in
                if answered.first() { continuation.resume(returning: path.availableInterfaces.first { $0.type == .loopback }) }
                monitor.cancel()
            }
            monitor.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 2) {
                if answered.first() { continuation.resume(returning: nil) }
                monitor.cancel()
            }
        }
    }

    final class Answered: Sendable {
        private let done = Mutex(false)
        /// True the first time only.
        func first() -> Bool {
            done.withLock { done in
                let first = !done
                done = true
                return first
            }
        }
    }

    final class Seen: Sendable {
        private let endpoints = Mutex<[MixerEndpoint]>([])
        func add(_ endpoint: MixerEndpoint) { endpoints.withLock { $0.append(endpoint) } }
        var all: [MixerEndpoint] { endpoints.withLock { $0 } }
    }
}
#endif
