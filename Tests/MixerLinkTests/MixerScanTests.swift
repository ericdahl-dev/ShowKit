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

    // MARK: What each search did (#1471)

    @Test("A search reports what it did: one query sent from a local port, one datagram read as a Mixer, then it listened out its time")
    func reportCountsSendsAndReplies() async throws {
        let mixer = try await FakeXAirMixer()
        let network = Self.loopback()
        let report = await MixerScanner.report(ScanPlan(networks: [network]), ports: [mixer.port], timeout: Loopback.mixedTimeout)
        #expect(report.found == [FoundMixer(host: "127.0.0.1", identity: Self.foh, interface: network.interface)])
        #expect(report.networks.count == 1)
        let outcome = try #require(report.networks.first)
        #expect(outcome.interfaceName == "lo0")
        #expect(outcome.end == .listened)
        #expect(outcome.sent == 1)
        #expect(outcome.sendFailures.isEmpty)
        #expect(outcome.readFailures.isEmpty)
        #expect(outcome.datagrams == 1)
        #expect(outcome.identified == 1)
        #expect(outcome.localPort != nil)
    }

    @Test("The one-network search (no interface) reports too, as one search held to no network")
    func reportUnbound() async throws {
        let mixer = try await FakeXAirMixer()
        let report = await MixerScanner.report(hosts: ["127.0.0.1"], ports: [mixer.port], timeout: Loopback.mixedTimeout)
        #expect(report.found == [FoundMixer(host: "127.0.0.1", identity: Self.foh)])
        #expect(report.networks.map(\.interfaceName) == [nil])
        #expect(report.networks.map(\.end) == [.listened])
        #expect(report.networks.map(\.identified) == [1])
    }

    @Test("A network whose interface is gone ends there, says so, and sends nothing")
    func reportInterfaceGone() async throws {
        let mixer = try await FakeXAirMixer()
        let report = await MixerScanner.report(ScanPlan(networks: [Self.loopback(name: "nosuch9")]), ports: [mixer.port],
                                               timeout: .milliseconds(300))
        #expect(report.found.isEmpty)
        #expect(report.networks.map(\.end) == [.interfaceGone("nosuch9")])
        #expect(report.networks.map(\.sent) == [0])
        #expect(report.networks.first?.localPort == nil)
        #expect(mixer.queries.isEmpty)
    }

    @Test("An address that never answers: the query is counted as sent, nothing is read")
    func reportSilent() async throws {
        var state = FakeXAirMixer.State()
        state.answers = false
        let mixer = try await FakeXAirMixer(state)
        let report = await MixerScanner.report(ScanPlan(networks: [Self.loopback()]), ports: [mixer.port], timeout: .milliseconds(300))
        let outcome = try #require(report.networks.first)
        #expect(outcome.end == .listened)
        #expect(outcome.sent == 1)
        #expect(outcome.datagrams == 0)
        #expect(outcome.identified == 0)
    }

    @Test("A reply no probe can read is counted as read but not as a Mixer")
    func reportUnreadableReply() async throws {
        let mixer = try await FakeTextMixer(answering: "WHO?", with: "not a mixer")
        let probe = MixerProbe(port: mixer.port, request: Array("WHO?".utf8)) { _ in nil }
        let report = await MixerScanner.report(hosts: ["127.0.0.1"], probes: [probe], timeout: Loopback.mixedTimeout)
        #expect(report.found.isEmpty)
        #expect(report.networks.map(\.datagrams) == [1])
        #expect(report.networks.map(\.identified) == [0])
    }

    @Test("A send the system refuses is counted by its errno, not as sent: the broadcast address, without SO_BROADCAST")
    func reportCountsSendFailuresByErrno() async throws {
        var state = FakeXAirMixer.State()
        state.answers = false
        let mixer = try await FakeXAirMixer(state)
        let report = await MixerScanner.report(hosts: ["255.255.255.255"], ports: [mixer.port], timeout: .milliseconds(300))
        let outcome = try #require(report.networks.first)
        // Which errno depends on the system (EACCES on Linux, EHOSTUNREACH on the macOS runner); one refusal, counted.
        #expect(outcome.sent == 0)
        #expect(outcome.sendFailures.values.reduce(0, +) == 1)
        #expect(outcome.sendFailures.keys.allSatisfy { $0 != 0 })
        #expect(outcome.end == .listened)
    }

    @Test("Nothing found and a network's reads refused with EPERM: the note says replies were blocked, even if another network listened normally")
    func repliesBlockedNote() {
        let blocked = NetworkScanOutcome(interfaceName: "en0", end: .listened, readFailures: [EPERM: 3])
        let listened = NetworkScanOutcome(interfaceName: "en7", end: .listened)
        let note = "Find Mixers was blocked from reading replies, so it can't tell if a Mixer answered. Enter the Mixer's IP address instead."
        #expect(ScanReport(found: [], networks: [blocked]).repliesBlockedNote == note)
        #expect(ScanReport(found: [], networks: [listened, blocked]).repliesBlockedNote == note)
    }

    @Test("No blocked note when a Mixer was found, when no read failed, or when reads failed with another errno")
    func noRepliesBlockedNote() {
        let blocked = NetworkScanOutcome(interfaceName: "en0", end: .listened, readFailures: [EPERM: 3])
        let listened = NetworkScanOutcome(interfaceName: "en0", end: .listened)
        let otherErrno = NetworkScanOutcome(interfaceName: "en0", end: .listened, readFailures: [ECONNREFUSED: 3])
        #expect(ScanReport(found: [FoundMixer(host: "10.0.0.20", identity: Self.foh)], networks: [blocked]).repliesBlockedNote == nil)
        #expect(ScanReport(found: [], networks: [listened]).repliesBlockedNote == nil)
        #expect(ScanReport(found: [], networks: [otherErrno]).repliesBlockedNote == nil)
    }

    @Test("scan(_:) is the report's Mixers")
    func scanIsTheReportsMixers() async throws {
        let mixer = try await FakeXAirMixer()
        let plan = ScanPlan(networks: [Self.loopback()])
        let found = await MixerScanner.scan(plan, ports: [mixer.port], timeout: Loopback.mixedTimeout)
        let report = await MixerScanner.report(plan, ports: [mixer.port], timeout: Loopback.mixedTimeout)
        #expect(found == report.found)
    }

    @Test("A row's id is its network and address; the old scan(hosts:) has no network")
    func foundMixerID() {
        #expect(FoundMixer(host: "10.0.0.20", identity: Self.foh).id == "/10.0.0.20")
        #expect(FoundMixer(host: "10.0.0.20", identity: Self.foh, interface: Self.loopback(name: "en2").interface).id == "en2/10.0.0.20")
    }
}
#endif
