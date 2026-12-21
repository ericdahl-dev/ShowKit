#if canImport(Network)
import MixerLink
import Testing

/// The network the Link is held to, as the status names it (ShowKit #104): the label Find Mixers gives it, or none.
@Suite("Mixer Link path")
struct MixerLinkPathTests {
    static func interface(_ kind: NetworkInterface.Kind, _ label: String) -> NetworkInterface {
        NetworkInterface(name: "en2", kind: kind, address: "10.0.0.2", netmask: "255.255.255.0", label: label)
    }

    @Test("A Link held to a network reads as Find Mixers labels it",
          arguments: [(NetworkInterface.Kind.wifi, "Wi-Fi"), (.wiredEthernet, "USB Ethernet"), (.wiredEthernet, "Ethernet")])
    func heldToANetwork(kind: NetworkInterface.Kind, label: String) {
        #expect(MixerLinkPath(interface: Self.interface(kind, label)).networkLabel == label)
    }

    @Test("A Link held to an \"Other network\", or to none, names no network")
    func noNetworkNamed() {
        #expect(MixerLinkPath(interface: Self.interface(.other, "Other network")).networkLabel == nil)
        #expect(MixerLinkPath(interface: nil).networkLabel == nil)
        #expect(MixerLinkPath(interface: nil) == .unbound)
        #expect(MixerLinkPath.unbound.networkLabel == nil)
    }
}
#endif
