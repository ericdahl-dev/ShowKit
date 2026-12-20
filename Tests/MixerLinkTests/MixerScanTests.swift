#if canImport(Network)
import Foundation
@testable import MixerLink
import Testing

/// Find mixers: ask every address on the device's own network for /xinfo (#289).
@Suite("Mixer scan")
struct MixerScanTests {
    @Test("On a home network (a /24) every other address is asked: not the network, the broadcast or the device itself")
    func homeNetwork() throws {
        let hosts = try #require(ScanRange(address: "192.168.1.23", netmask: "255.255.255.0")).hosts
        #expect(hosts.count == 253)
        #expect(hosts.first == "192.168.1.1")
        #expect(hosts.last == "192.168.1.254")
        #expect(!hosts.contains("192.168.1.23"))
        #expect(!hosts.contains("192.168.1.0"))
        #expect(!hosts.contains("192.168.1.255"))
    }

    @Test("A big network (a /16) is scanned only in the /22 around the device: at most 1,022 addresses")
    func bigNetwork() throws {
        let hosts = try #require(ScanRange(address: "10.20.5.7", netmask: "255.255.0.0")).hosts
        #expect(hosts.count == 1_021)
        #expect(hosts.first == "10.20.4.1")
        #expect(hosts.last == "10.20.7.254")
    }

    @Test("The scan finds a mixer that answers /xinfo, with its name, model and address, and only asks /xinfo")
    func findsMixer() async throws {
        let mixer = try await FakeXAirMixer()
        let found = await MixerScanner.scan(hosts: ["127.0.0.1"], ports: [mixer.port], timeout: Loopback.mixedTimeout)
        #expect(found == [FoundMixer(host: "127.0.0.1", identity: MixerIdentity(networkName: "FOH-XR18", model: "XR18", firmware: "1.22"))])
        #expect(mixer.queries == ["/xinfo"])
    }

    @Test("A mixer that doesn't answer isn't listed, and the scan still ends at its timeout")
    func silent() async throws {
        var state = FakeXAirMixer.State()
        state.answers = false
        let mixer = try await FakeXAirMixer(state)
        let started = ContinuousClock.now
        let found = await MixerScanner.scan(hosts: ["127.0.0.1"], ports: [mixer.port], timeout: .milliseconds(300))
        #expect(found.isEmpty)
        #expect(ContinuousClock.now - started < .seconds(2))
    }

    @Test("An X32 answering on its own port (10023, not the X-Air's 10024) is found too, from the same scan")
    func findsAnX32OnItsPort() async throws {
        var silent = FakeXAirMixer.State()
        silent.answers = false
        let xAirPort = try await FakeXAirMixer(silent)
        let x32 = try await FakeXAirMixer(.x32())
        let found = await MixerScanner.scan(hosts: ["127.0.0.1"], ports: [xAirPort.port, x32.port], timeout: Loopback.mixedTimeout)
        #expect(found == [FoundMixer(host: "127.0.0.1", identity: MixerIdentity(networkName: "FOH-X32", model: "X32", firmware: "4.06"))])
    }

    @Test("Find Mixers asks the X-Air's port and the X32's by default")
    func defaultPorts() {
        #expect(MixerScanner.defaultPorts == [10024, 10023])
    }

    @Test("Find mixers asks each family its own way: a family probed with plain text, not /xinfo, is found too (#442)")
    func findsAFamilyWithItsOwnProbe() async throws {
        let mixer = try await FakeTextMixer(answering: "WHO?", with: "FOH,TEST,1.0")
        let probe = MixerProbe(port: mixer.port, request: Array("WHO?".utf8)) { data in
            let parts = String(decoding: data, as: UTF8.self).split(separator: ",").map(String.init)
            return parts.count == 3 ? MixerIdentity(networkName: parts[0], model: parts[1], firmware: parts[2]) : nil
        }
        let found = await MixerScanner.scan(hosts: ["127.0.0.1"], probes: [probe], timeout: Loopback.mixedTimeout)
        #expect(found == [FoundMixer(host: "127.0.0.1", identity: MixerIdentity(networkName: "FOH", model: "TEST", firmware: "1.0"))])
        #expect(mixer.requests == ["WHO?"])
    }

    @Test("By default Find mixers asks every family in the registry")
    func defaultProbes() {
        #expect(MixerScanner.defaultPorts == MixerFamily.probes.map(\.port))
    }

    // MARK: Every network, each on its own interface (#92)

    /// A network on lo0, named and labeled as a test chooses, asking `hosts`.
    static func loopback(_ label: String = "Loopback", kind: NetworkInterface.Kind = .other, name: String = "lo0",
                         hosts: [String] = ["127.0.0.1"]) -> ScanNetwork {
        ScanNetwork(interface: NetworkInterface(name: name, kind: kind, address: "127.0.0.1", netmask: "255.0.0.0", label: label),
                    range: ScanRange(hosts: hosts))
    }

    static let foh = MixerIdentity(networkName: "FOH-XR18", model: "XR18", firmware: "1.22")

    @Test("A scan bound to an interface (lo0) still finds the mixer there, and says which network found it")
    func boundToLoopbackStillFinds() async throws {
        let mixer = try await FakeXAirMixer()
        let network = Self.loopback()
        let found = await MixerScanner.scan(ScanPlan(networks: [network]), ports: [mixer.port], timeout: Loopback.mixedTimeout)
        #expect(found == [FoundMixer(host: "127.0.0.1", identity: Self.foh, interface: network.interface)])
        #expect(found.first?.interface?.name == "lo0")
        #expect(found.first?.id == "lo0/127.0.0.1")
        #expect(mixer.queries == ["/xinfo"])
    }

    @Test("A network whose interface is gone is skipped, never asked unbound on another network")
    func unknownInterfaceIsNotScannedUnbound() async throws {
        let mixer = try await FakeXAirMixer()
        let found = await MixerScanner.scan(ScanPlan(networks: [Self.loopback(name: "nosuch9")]), ports: [mixer.port],
                                            timeout: .milliseconds(300))
        #expect(found.isEmpty)
        #expect(mixer.queries.isEmpty)
    }

    @Test("One mixer answering on two networks is two rows, one per network, wired first; nothing merges them (#89)")
    func sameMixerOnTwoNetworksIsTwoRows() async throws {
        let mixer = try await FakeXAirMixer()
        let wired = Self.loopback("USB Ethernet", kind: .wiredEthernet), wifi = Self.loopback("Wi-Fi", kind: .wifi)
        let found = await MixerScanner.scan(ScanPlan(networks: [wired, wifi]), ports: [mixer.port], timeout: Loopback.mixedTimeout)
        #expect(found == [FoundMixer(host: "127.0.0.1", identity: Self.foh, interface: wired.interface),
                          FoundMixer(host: "127.0.0.1", identity: Self.foh, interface: wifi.interface)])
    }

    @Test("Two networks are searched at the same time: about as long as one, not twice as long")
    func twoInterfacesScanConcurrently() async throws {
        var silent = FakeXAirMixer.State()
        silent.answers = false
        let mixer = try await FakeXAirMixer(silent)
        // About a second of pacing each (2 ms an address), so asking them one after the other would show.
        let hosts = (1...250).map { "127.0.0.\($0)" } + (1...250).map { "127.0.1.\($0)" }
        let timeout = Duration.milliseconds(500)

        var started = ContinuousClock.now
        _ = await MixerScanner.scan(ScanPlan(networks: [Self.loopback(hosts: hosts)]), ports: [mixer.port], timeout: timeout)
        let one = ContinuousClock.now - started

        started = ContinuousClock.now
        _ = await MixerScanner.scan(ScanPlan(networks: [Self.loopback("A", hosts: hosts), Self.loopback("B", hosts: hosts)]),
                                    ports: [mixer.port], timeout: timeout)
        let two = ContinuousClock.now - started
        #expect(two < one * 1.4, "one network took \(one), two took \(two)")
    }

    @Test("A row's id is its network and address; the old scan(hosts:) has no network")
    func foundMixerID() {
        #expect(FoundMixer(host: "10.0.0.20", identity: Self.foh).id == "/10.0.0.20")
        #expect(FoundMixer(host: "10.0.0.20", identity: Self.foh, interface: Self.loopback(name: "en2").interface).id == "en2/10.0.0.20")
    }
}
#endif
