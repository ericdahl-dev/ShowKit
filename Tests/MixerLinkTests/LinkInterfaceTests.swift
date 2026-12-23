#if canImport(Network)
import Foundation
@testable import MixerLink
import Network
import Observation
import OSC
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

    @Test("A Link told a network its connection can't be held to still links, unbound, and reports no network")
    @MainActor
    func linkOnUnlistedInterfaceReportsNone() async throws {
        let mixer = try await FakeXAirMixer()
        // As in MixerLinkEndToEndTests: on a busy runner one connect can time out, and the Link keeps trying.
        // The controller is told lo0 is listed; the connection's own lookup (the system's monitor, which doesn't list
        // lo0) decides, and the Link reports what the connection is held to: nothing.
        let link = MixerLinkController(timeout: Loopback.mixedTimeout, renewEvery: .milliseconds(100), listsInterface: { _ in true })

        await link.connect(to: "127.0.0.1:\(mixer.port)", interfaceName: "lo0", usbChannelCount: 0)

        #expect(await eventually(30) { link.identity?.networkName == "FOH-XR18" }, "\(link.status)")
        #expect(link.interfaceName == nil, "never a network the connection isn't held to")
    }

    // MARK: What the Link vouches for: the network its connection is held to, at connect and on every rebuild

    @Test("A Link told a network the system lists is held to it, and reports it")
    @MainActor
    func listedInterfaceIsReported() async {
        let seen = Seen()
        let link = MixerLinkController(makeDriver: { endpoint, _ in
            seen.add(endpoint)
            return FakeMixerDriver()
        }, listsInterface: { $0 == "en2" })

        await link.connect(to: "10.0.0.20", interfaceName: "en2", usbChannelCount: 0)

        #expect(link.interfaceName == "en2")
        #expect(seen.all.map(\.interfaceName) == ["en2"])
    }

    nonisolated static let usbEthernet = NetworkInterface(name: "en2", kind: .wiredEthernet, address: "10.0.0.2",
                                                          netmask: "255.255.255.0", label: "USB Ethernet")

    @Test("A Link on a network names it, as Find Mixers labels it: USB Ethernet, not Wi-Fi (#104)")
    @MainActor
    func linkNamesItsNetwork() async {
        let link = MixerLinkController(makeDriver: { _, _ in FakeMixerDriver() }, listsInterface: { $0 == "en2" })

        await link.connect(to: "10.0.0.20", on: Self.usbEthernet, usbChannelCount: 0)

        #expect(link.interfaceName == "en2")
        #expect(link.status == .up(MixerIdentity(networkName: "FOH", model: "XR18", firmware: "1.22"),
                                   path: MixerLinkPath(interface: Self.usbEthernet)))
        #expect(link.status.settingsText { _ in "" } == "Connected to an X Air · FOH (XR18) · USB Ethernet")
    }

    @Test("A Link to a typed address is held to no network and names none (#104)")
    @MainActor
    func typedAddressNamesNoNetwork() async {
        let link = MixerLinkController(makeDriver: { _, _ in FakeMixerDriver() }, listsInterface: { _ in true })

        await link.connect(to: "10.0.0.20", usbChannelCount: 0)

        #expect(link.interfaceName == nil)
        #expect(link.status.settingsText { _ in "" } == "Connected to an X Air · FOH (XR18)")
    }

    @Test("When a rebuild drops the network or takes it back, the network and the status change, and views are told (#99 N4)")
    @MainActor
    func bindingChangeIsObserved() async throws {
        let seen = Seen()
        let link = MixerLinkController(makeDriver: { endpoint, _ in
            seen.add(endpoint)
            return FakeMixerDriver()
        }, listsInterface: { $0 == "en2" })
        await link.connect(to: "10.0.0.20", on: Self.usbEthernet, usbChannelCount: 0)
        let binding = try #require(seen.all.last?.binding)

        // Unplugged, and the connection rebuilt unbound.
        let dropped = Flag()
        withObservationTracking { _ = link.interfaceName } onChange: { dropped.set() }
        binding.record(nil)
        #expect(await eventually { dropped.isSet && link.interfaceName == nil })
        #expect(link.status.settingsText { _ in "" } == "Connected to an X Air · FOH (XR18)")

        // Plugged back in, and the next rebuild held to it again.
        let restored = Flag()
        withObservationTracking { _ = link.status } onChange: { restored.set() }
        binding.record("en2")
        #expect(await eventually { restored.isSet && link.interfaceName == "en2" })
        #expect(link.status.settingsText { _ in "" } == "Connected to an X Air · FOH (XR18) · USB Ethernet")
    }

    @Test("After a reconnect, a late change from the old connection's binding is ignored: only the current one speaks")
    @MainActor
    func oldBindingIsIgnored() async throws {
        let seen = Seen()
        let link = MixerLinkController(makeDriver: { endpoint, _ in
            seen.add(endpoint)
            return FakeMixerDriver()
        }, listsInterface: { $0 == "en2" || $0 == "en3" })
        await link.connect(to: "10.0.0.20", on: Self.usbEthernet, usbChannelCount: 0)
        // Kept alive here, as a connection still being torn down would keep it.
        let old = try #require(seen.all.last?.binding)
        await link.connect(to: "10.0.0.20", on: Self.thunderbolt, usbChannelCount: 0)
        let current = try #require(seen.all.last?.binding)
        #expect(old !== current)
        #expect(link.interfaceName == "en3")

        // The old connection is rebuilt unbound after the reconnect; its hop to the main actor arrives late, and the
        // Link keeps the network the current connection holds.
        old.record(nil)
        let moved = await eventually(0.2) { link.interfaceName != "en3" }
        #expect(!moved, "the old binding's change never reaches the Link")
        #expect(link.status.settingsText { _ in "" } == "Connected to an X Air · FOH (XR18) · Thunderbolt Ethernet")

        // The current binding still speaks for it.
        current.record(nil)
        #expect(await eventually { link.interfaceName == nil })
    }

    nonisolated static let thunderbolt = NetworkInterface(name: "en3", kind: .wiredEthernet, address: "10.0.0.3",
                                                          netmask: "255.255.255.0", label: "Thunderbolt Ethernet")

    @Test("A Link told a network the system doesn't list connects unbound, and reports no network")
    @MainActor
    func unlistedInterfaceIsNotReported() async {
        let seen = Seen()
        let link = MixerLinkController(makeDriver: { endpoint, _ in
            seen.add(endpoint)
            return FakeMixerDriver()
        }, listsInterface: { _ in false })

        await link.connect(to: "10.0.0.20", interfaceName: "en2", usbChannelCount: 0)

        #expect(link.identity != nil)
        #expect(link.interfaceName == nil)
        #expect(seen.all.map(\.interfaceName) == [nil])
    }

    @Test("A connection held to lo0 carries the Mixer's replies, and records lo0")
    func boundConnectionCarriesReplies() async throws {
        let loopback = try #require(await Self.loopbackInterface(), "no loopback interface from NWPathMonitor")
        let mixer = try await FakeXAirMixer()
        let lookup = Switchable(loopback)
        let binding = LinkBinding(lookup: { lookup.find($0) })
        var endpoint = MixerEndpoint(host: "127.0.0.1", port: mixer.port, interfaceName: "lo0")
        endpoint.binding = binding
        let client = OSCUDPClient(endpoint: endpoint)

        let reply = try await client.request(OSCMessage("/xinfo", []), timeout: Loopback.replyTimeout)

        #expect(reply.address == "/xinfo")
        #expect(binding.interfaceName == "lo0")
    }

    @Test("A rebuild after the interface vanished is unbound and records none; one after it came back is held to it again")
    func rebuildRecordsWhatItHolds() async throws {
        let loopback = try #require(await Self.loopbackInterface(), "no loopback interface from NWPathMonitor")
        let mixer = try await FakeXAirMixer()
        let lookup = Switchable(loopback)
        let binding = LinkBinding(lookup: { lookup.find($0) })
        var endpoint = MixerEndpoint(host: "127.0.0.1", port: mixer.port, interfaceName: "lo0")
        endpoint.binding = binding
        let client = OSCUDPClient(endpoint: endpoint)
        _ = try await client.request(OSCMessage("/xinfo", []), timeout: Loopback.replyTimeout)
        #expect(binding.interfaceName == "lo0")

        // Unplugged: the system no longer lists it, and the connection fails.
        lookup.set(nil)
        await client.connectionFailed(.posix(.ENETDOWN))
        let unbound = try await client.request(OSCMessage("/xinfo", []), timeout: Loopback.replyTimeout)
        #expect(unbound.address == "/xinfo", "the rebuilt connection is unbound and still reaches the Mixer")
        #expect(binding.interfaceName == nil)

        // Plugged back in, and the next rebuild.
        lookup.set(loopback)
        await client.connectionFailed(.posix(.ENETDOWN))
        let bound = try await client.request(OSCMessage("/xinfo", []), timeout: Loopback.replyTimeout)
        #expect(bound.address == "/xinfo")
        #expect(binding.interfaceName == "lo0")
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

    @Test("The WING's knock doesn't record its network: the Link reports what its OSC connection is held to")
    func wingKnockDoesNotRecord() async throws {
        let loopback = try #require(await Self.loopbackInterface(), "no loopback interface from NWPathMonitor")
        let wing = try await FakeWing(.init(answersOSC: false))
        // The adapter is out when the OSC connection is built: it's unbound, and records none.
        let lookup = Switchable(nil)
        let binding = LinkBinding(lookup: { lookup.find($0) })
        var endpoint = MixerEndpoint(host: "127.0.0.1", port: wing.port, interfaceName: "lo0")
        endpoint.binding = binding
        let driver = WingDriver(endpoint: endpoint, oscPort: wing.oscPort, timeout: Loopback.replyTimeout)
        #expect(binding.interfaceName == nil)

        // Plugged back in: the next knock (the WING's renewal identifies again) may be held to it, but the OSC
        // connection the reads go over is still unbound.
        lookup.set(loopback)
        _ = try await driver.identify()

        #expect(binding.interfaceName == nil, "the knock's own connection mustn't speak for the OSC connection")
    }

    /// A lookup a test switches: finds `interface` by its name, or nothing once it's gone.
    final class Switchable: Sendable {
        private let current: Mutex<NWInterface?>
        init(_ interface: NWInterface?) { current = Mutex(interface) }
        func set(_ interface: NWInterface?) { current.withLock { $0 = interface } }
        func find(_ name: String) -> NWInterface? { current.withLock { $0?.name == name ? $0 : nil } }
    }

    final class Flag: Sendable {
        private let value = Mutex(false)
        func set() { value.withLock { $0 = true } }
        var isSet: Bool { value.withLock { $0 } }
    }

    final class Seen: Sendable {
        private let endpoints = Mutex<[MixerEndpoint]>([])
        func add(_ endpoint: MixerEndpoint) { endpoints.withLock { $0.append(endpoint) } }
        var all: [MixerEndpoint] { endpoints.withLock { $0 } }
    }
}
#endif
