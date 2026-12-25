@testable import MixerLink
import Testing

/// Find Mixers searches every connected network (#92): which interfaces count, how each is labeled, link-local
/// networks reported instead of scanned, and the budget. Pure, so it runs on Linux and macOS, with the interface list
/// passed in rather than read from the machine running the tests.
@Suite("Scan plan")
struct ScanPlanTests {
    /// An IPv4 interface that is up and running, as `getifaddrs` and NWPathMonitor would report it.
    func fact(_ name: String, _ address: String, _ netmask: String = "255.255.255.0",
              _ pathType: InterfaceFact.PathType? = .wiredEthernet,
              flags: InterfaceFact.Flags = [.up, .running]) -> InterfaceFact {
        InterfaceFact(name: name, address: address, netmask: netmask, flags: flags, pathType: pathType)
    }

    @Test("Wi-Fi and USB Ethernet are both scanned, the wired network first")
    func wifiAndUSBEthernetAreBothScanned() {
        let plan = ScanPlan.make(from: [fact("en0", "10.0.0.5", "255.255.255.0", .wifi),
                                        fact("en2", "192.168.1.20", "255.255.255.0", .wiredEthernet)], isIOS: true)
        #expect(plan.networks.map(\.interface.name) == ["en2", "en0"])
        #expect(plan.networks.map(\.interface.label) == ["USB Ethernet", "Wi-Fi"])
        #expect(plan.networks.map(\.interface.kind) == [.wiredEthernet, .wifi])
        #expect(plan.networks[0].range == ScanRange(address: "192.168.1.20", netmask: "255.255.255.0"))
        #expect(plan.networks[1].range == ScanRange(address: "10.0.0.5", netmask: "255.255.255.0"))
        #expect(plan.linkLocalOnly.isEmpty)
        #expect(plan.overBudget.isEmpty)
    }

    @Test("Two networks on the same range stay two: the same addresses, asked on each interface")
    func overlappingRangesStaySeparate() {
        let plan = ScanPlan.make(from: [fact("en0", "192.168.1.23", "255.255.255.0", .wifi),
                                        fact("en2", "192.168.1.40", "255.255.255.0", .wiredEthernet)], isIOS: true)
        #expect(plan.networks.count == 2)
        #expect(Set(plan.networks.map(\.interface.name)) == ["en0", "en2"])
        #expect(plan.networks.allSatisfy { $0.range.hosts.contains("192.168.1.1") })
    }

    @Test("Loopback, point-to-point (VPN, cellular) and cellular interfaces are left out")
    func loopbackPointToPointAndCellularAreLeftOut() {
        let plan = ScanPlan.make(from: [
            fact("lo0", "127.0.0.1", "255.0.0.0", .loopback, flags: [.up, .running, .loopback]),
            fact("utun3", "10.8.0.2", "255.255.255.0", .other, flags: [.up, .running, .pointToPoint]),
            fact("pdp_ip0", "10.120.4.9", "255.255.255.0", nil, flags: [.up, .running, .pointToPoint]),
            fact("en9", "10.64.0.2", "255.255.255.0", .cellular),
        ], isIOS: true)
        #expect(plan.networks.isEmpty)
        #expect(plan.linkLocalOnly.isEmpty)
        #expect(plan.overBudget.isEmpty)
    }

    @Test("An interface that is up but not running (an adapter with its cable out) is left out")
    func notRunningIsLeftOut() {
        let plan = ScanPlan.make(from: [fact("en2", "192.168.1.20", "255.255.255.0", .wiredEthernet, flags: [.up]),
                                        fact("en3", "192.168.2.20", "255.255.255.0", .wiredEthernet, flags: [.running])],
                                 isIOS: true)
        #expect(plan.networks.isEmpty)
    }

    @Test("A bridge (Internet Sharing, a VM, the Personal Hotspot) is left out")
    func bridgeIsLeftOut() {
        let plan = ScanPlan.make(from: [fact("bridge100", "192.168.2.1", "255.255.255.0", .other)], isIOS: false)
        #expect(plan.networks.isEmpty)
    }

    @Test("An en interface NWPathMonitor doesn't list is kept as \"Other network\"; anything else unlisted is left out")
    func unlistedEnInterfaceIsOtherNetwork() {
        let plan = ScanPlan.make(from: [fact("en5", "172.16.0.9", "255.255.255.0", nil),
                                        fact("vmnet8", "172.16.9.1", "255.255.255.0", nil)], isIOS: true)
        #expect(plan.networks.map(\.interface.name) == ["en5"])
        #expect(plan.networks.first?.interface.label == "Other network")
        #expect(plan.networks.first?.interface.kind == .other)
    }

    @Test("A network with only a self-assigned 169.254 address is reported, never scanned")
    func linkLocalIsReportedNotScanned() {
        let plan = ScanPlan.make(from: [fact("en0", "10.0.0.5", "255.255.255.0", .wifi),
                                        fact("en2", "169.254.7.9", "255.255.0.0", .wiredEthernet)], isIOS: true)
        #expect(plan.networks.map(\.interface.name) == ["en0"])
        #expect(plan.linkLocalOnly.map(\.name) == ["en2"])
        #expect(plan.linkLocalOnly.first?.isLinkLocal == true)
        #expect(plan.linkLocalOnly.first?.label == "USB Ethernet")
    }

    @Test("A network with a usable address and a 169.254 one is scanned on the usable one, with no note")
    func usableAddressBeatsLinkLocal() {
        let plan = ScanPlan.make(from: [fact("en2", "169.254.7.9", "255.255.0.0", .wiredEthernet),
                                        fact("en2", "192.168.1.20", "255.255.255.0", .wiredEthernet)], isIOS: true)
        #expect(plan.networks.map(\.interface.address) == ["192.168.1.20"])
        #expect(plan.linkLocalOnly.isEmpty)
    }

    @Test("The note for a link-local network says Find Mixers can't search it and a router is needed, in the network's own name")
    func noUsableAddressNote() {
        let iOS = ScanPlan.make(from: [fact("en2", "169.254.7.9", "255.255.0.0", .wiredEthernet),
                                       fact("en0", "169.254.30.1", "255.255.0.0", .wifi)], isIOS: true)
        #expect(iOS.linkLocalOnly.map(\.noUsableAddressNote) == [
            "USB Ethernet has no address, so Find Mixers can't search it. Connect the Mixer and this device to a router.",
            "Wi-Fi has no address, so Find Mixers can't search it. Connect the Mixer and this device to a router.",
        ])
        let mac = ScanPlan.make(from: [fact("en7", "169.254.7.9", "255.255.0.0", .wiredEthernet)], isIOS: false)
        #expect(mac.linkLocalOnly.map(\.noUsableAddressNote) == [
            "Ethernet has no address, so Find Mixers can't search it. Connect the Mixer and this device to a router.",
        ])
    }

    @Test("An \"Other network\" is \"This network\" in the note, on the iPhone and the Mac alike")
    func noUsableAddressNoteOnOtherNetwork() {
        for isIOS in [true, false] {
            let plan = ScanPlan.make(from: [fact("en5", "169.254.7.9", "255.255.0.0", nil)], isIOS: isIOS)
            #expect(plan.linkLocalOnly.map(\.label) == ["Other network"], "Find Mixers still lists it by its label")
            #expect(plan.linkLocalOnly.map(\.noUsableAddressNote) == [
                "This network has no address, so Find Mixers can't search it. Connect the Mixer and this device to a router.",
            ])
        }
    }

    @Test("At most four networks, wired first; at most 2,048 addresses, the rest reported as over the budget")
    func budgetKeepsWiredFirst() {
        let five = ScanPlan.make(from: [
            fact("en0", "10.0.0.5", "255.255.255.0", .wifi),
            fact("en5", "10.0.5.5", "255.255.255.0", nil),
            fact("en2", "10.0.2.5", "255.255.255.0", .wiredEthernet),
            fact("en3", "10.0.3.5", "255.255.255.0", .wiredEthernet),
            fact("en4", "10.0.4.5", "255.255.255.0", .wiredEthernet),
        ], isIOS: false)
        #expect(five.networks.map(\.interface.name) == ["en2", "en3", "en4", "en0"])
        #expect(five.overBudget.map(\.name) == ["en5"])

        // A /22 is 1,021 addresses besides the device's own: two fit in 2,048, a third doesn't.
        let three = ScanPlan.make(from: [
            fact("en0", "10.1.0.5", "255.255.252.0", .wifi),
            fact("en2", "10.2.0.5", "255.255.252.0", .wiredEthernet),
            fact("en3", "10.3.0.5", "255.255.252.0", .wiredEthernet),
        ], isIOS: true)
        #expect(three.networks.map(\.interface.name) == ["en2", "en3"])
        #expect(three.networks.reduce(0) { $0 + $1.range.hosts.count } <= 2_048)
        #expect(three.overBudget.map(\.name) == ["en0"])
    }

    @Test("Wired Ethernet is \"USB Ethernet\" on an iPhone or iPad and \"Ethernet\" on a Mac; Wi-Fi is \"Wi-Fi\" on both")
    func labelsPerPlatform() {
        let facts = [fact("en0", "10.0.0.5", "255.255.255.0", .wifi), fact("en2", "192.168.1.20", "255.255.255.0", .wiredEthernet)]
        #expect(ScanPlan.make(from: facts, isIOS: true).networks.map(\.interface.label) == ["USB Ethernet", "Wi-Fi"])
        #expect(ScanPlan.make(from: facts, isIOS: false).networks.map(\.interface.label) == ["Ethernet", "Wi-Fi"])
    }

    @Test("No usable network: an empty plan, with nothing to report")
    func noNetwork() {
        let plan = ScanPlan.make(from: [], isIOS: true)
        #expect(plan.networks.isEmpty && plan.linkLocalOnly.isEmpty && plan.overBudget.isEmpty)
    }

    @Test("The old single-network rule is kept for the deprecated currentNetwork(): en0 first, else the first other en interface")
    func currentNetworkStillPrefersEn0() {
        let en0 = fact("en0", "10.0.0.5", "255.255.255.0", .wifi)
        let en2 = fact("en2", "192.168.1.20", "255.255.255.0", .wiredEthernet)
        let lo0 = fact("lo0", "127.0.0.1", "255.0.0.0", .loopback, flags: [.up, .running, .loopback])
        #expect(ScanRange.firstNetwork(from: [lo0, en2, en0]) == ScanRange(address: "10.0.0.5", netmask: "255.255.255.0"))
        #expect(ScanRange.firstNetwork(from: [lo0, en2]) == ScanRange(address: "192.168.1.20", netmask: "255.255.255.0"))
        #expect(ScanRange.firstNetwork(from: [lo0]) == nil)
        // As before #92: an interface that is down doesn't count, one that is up but not running still does, and a
        // 169.254 address is still a /22 around the device.
        let en0Down = fact("en0", "10.0.0.5", "255.255.255.0", .wifi, flags: [])
        #expect(ScanRange.firstNetwork(from: [en0Down, en2]) == ScanRange(address: "192.168.1.20", netmask: "255.255.255.0"))
        let notRunning = fact("en0", "10.0.0.5", "255.255.255.0", .wifi, flags: [.up])
        #expect(ScanRange.firstNetwork(from: [notRunning]) == ScanRange(address: "10.0.0.5", netmask: "255.255.255.0"))
        let linkLocal = fact("en2", "169.254.7.9", "255.255.0.0", .wiredEthernet)
        #expect(ScanRange.firstNetwork(from: [linkLocal])?.hosts.count == 1_021)
    }

    // MARK: Why each interface was searched or left out (#1471)

    @Test("Each interface's reason is recorded in the facts' order: searched, link-local, or why it was left out")
    func explainSaysWhyForEachFact() {
        let facts = [
            fact("lo0", "127.0.0.1", "255.0.0.0", .loopback, flags: [.up, .running, .loopback]),
            fact("utun3", "10.8.0.2", "255.255.255.0", .other, flags: [.up, .running, .pointToPoint]),
            fact("en3", "192.168.2.20", "255.255.255.0", .wiredEthernet, flags: [.up]),
            fact("en9", "10.64.0.2", "255.255.255.0", .cellular),
            fact("bridge100", "192.168.2.1", "255.255.255.0", .other),
            fact("vmnet8", "172.16.9.1", "255.255.255.0", nil),
            fact("en0", "10.0.0.5", "255.255.255.0", .wifi),
            fact("en0", "10.0.1.5", "255.255.255.0", .wifi),
            fact("en2", "169.254.7.9", "255.255.0.0", .wiredEthernet),
            fact("en4", "169.254.8.9", "255.255.0.0", .wiredEthernet),
            fact("en4", "192.168.4.20", "255.255.255.0", .wiredEthernet),
            fact("en6", "10.0.6.5", "255.255.255.255", .wiredEthernet),
        ]
        let explained = ScanPlan.explain(facts, isIOS: false)
        #expect(explained.decisions == [
            .loopback, .pointToPoint, .notUpAndRunning, .notWiFiOrEthernet(.cellular), .notWiFiOrEthernet(.other),
            .unlistedNotEn, .searched, .otherAddressOfSameInterface, .linkLocalOnly, .otherAddressOfSameInterface,
            .searched, .noRange,
        ])
        #expect(explained.plan == ScanPlan.make(from: facts, isIOS: false))
        #expect(explained.plan.networks.map(\.interface.name) == ["en4", "en0"])
    }

    @Test("A network left out to keep the search short is recorded as over the budget")
    func explainSaysOverBudget() {
        let facts = [
            fact("en0", "10.1.0.5", "255.255.252.0", .wifi),
            fact("en2", "10.2.0.5", "255.255.252.0", .wiredEthernet),
            fact("en3", "10.3.0.5", "255.255.252.0", .wiredEthernet),
        ]
        #expect(ScanPlan.explain(facts, isIOS: true).decisions == [.overBudget, .searched, .searched])
    }

    @Test("The old single-network rule says which interface and address it chose, and the rule's reason when none")
    func firstNetworkChoiceNamesTheInterface() throws {
        let en0 = fact("en0", "10.0.0.5", "255.255.255.0", .wifi)
        let en2 = fact("en2", "192.168.1.20", "255.255.255.0", .wiredEthernet)
        let lo0 = fact("lo0", "127.0.0.1", "255.0.0.0", .loopback, flags: [.up, .running, .loopback])
        let chosen = try #require(ScanRange.firstNetworkChoice(from: [lo0, en2, en0]))
        #expect(chosen.name == "en0")
        #expect(chosen.address == "10.0.0.5")
        #expect(chosen.range == ScanRange(address: "10.0.0.5", netmask: "255.255.255.0"))
        #expect(try #require(ScanRange.firstNetworkChoice(from: [lo0, en2])).name == "en2")
        #expect(ScanRange.firstNetworkChoice(from: [lo0]) == nil)
    }

    // MARK: The network of a Link's connection, from the device's address on it (#118)

    @Test("The device's address on a connection gives the network Find Mixers would show, with the same label", arguments: [true, false])
    func networkAtAnAddress(isIOS: Bool) {
        let facts = [fact("en0", "10.0.0.5", "255.255.255.0", .wifi), fact("en2", "192.168.1.20", "255.255.255.0", .wiredEthernet),
                     fact("en3", "169.254.7.7", "255.255.0.0", .wiredEthernet)]
        let shown = ScanPlan.make(from: facts, isIOS: isIOS)

        #expect(ScanPlan.network(at: "10.0.0.5", in: facts, isIOS: isIOS)?.label == "Wi-Fi")
        for network in shown.networks.map(\.interface) + shown.linkLocalOnly {
            #expect(ScanPlan.network(at: network.address, in: facts, isIOS: isIOS) == network)
        }
    }

    @Test("An address on no interface, on one Find Mixers leaves out, or on two gives no network")
    func noNetworkAtAnAddress() {
        let facts = [fact("utun3", "10.8.0.2", "255.255.255.0", .other, flags: [.up, .running, .pointToPoint]),
                     fact("en0", "10.0.0.5", "255.255.255.0", .wifi), fact("en2", "10.0.0.5", "255.255.255.0", .wiredEthernet)]

        #expect(ScanPlan.network(at: "10.0.0.9", in: facts, isIOS: true) == nil)
        #expect(ScanPlan.network(at: "10.8.0.2", in: facts, isIOS: true) == nil)
        #expect(ScanPlan.network(at: "10.0.0.5", in: facts, isIOS: true) == nil, "Wi-Fi or Ethernet: never a guess")
    }
}
