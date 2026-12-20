#if canImport(Network)
@testable import MixerLink
import Network
import Testing

/// The system's interface list (#92): getifaddrs, typed by NWPathMonitor. The planner's rules are tested on facts
/// passed in (ScanPlanTests); these check only that the system's list arrives, on the Mac running the tests.
@Suite("System network interfaces")
struct SystemNetworkInterfacesTests {
    @Test("The system's list holds lo0 at 127.0.0.1, flagged loopback, up and running")
    func loopbackIsListed() async throws {
        let facts = await SystemNetworkInterfaces().interfaceFacts()
        let lo0 = try #require(facts.first { $0.name == "lo0" && $0.address == "127.0.0.1" })
        #expect(lo0.flags.contains([.up, .running, .loopback]))
        #expect(lo0.netmask == "255.0.0.0")
        #expect(facts.allSatisfy { ScanRange.parse($0.address) != nil }, "IPv4 only")
    }

    @Test("NWPathMonitor's interface types map one to one")
    func pathTypes() {
        #expect(InterfaceFact.PathType(.wifi) == .wifi)
        #expect(InterfaceFact.PathType(.wiredEthernet) == .wiredEthernet)
        #expect(InterfaceFact.PathType(.cellular) == .cellular)
        #expect(InterfaceFact.PathType(.loopback) == .loopback)
        #expect(InterfaceFact.PathType(.other) == .other)
    }

    struct FakeInterfaces: NetworkInterfaceProvider {
        let facts: [InterfaceFact]
        func interfaceFacts() async -> [InterfaceFact] { facts }
    }

    @Test("The current plan is made from the provider's facts, labeled for this platform")
    func currentPlanUsesTheProvider() async {
        let plan = await ScanPlan.current(FakeInterfaces(facts: [
            InterfaceFact(name: "en0", address: "10.0.0.5", netmask: "255.255.255.0", flags: [.up, .running], pathType: .wifi),
            InterfaceFact(name: "en2", address: "192.168.1.20", netmask: "255.255.255.0", flags: [.up, .running], pathType: .wiredEthernet),
        ]))
        #expect(plan.networks.map(\.interface.name) == ["en2", "en0"])
        #if os(iOS)
        #expect(plan.networks.first?.interface.label == "USB Ethernet")
        #else
        #expect(plan.networks.first?.interface.label == "Ethernet")
        #endif
    }

    @Test("The system's plan never holds loopback")
    func systemPlanLeavesOutLoopback() async {
        let plan = await ScanPlan.current()
        #expect(!plan.networks.contains { $0.interface.name == "lo0" })
    }
}
#endif
