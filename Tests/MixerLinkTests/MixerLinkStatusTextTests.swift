#if canImport(Network)
import MixerLink
import Testing

/// What Settings › Mixer Link says: before connecting, which Mixers the Link works with; once up, what kind of Mixer
/// it is on.
@Suite("Mixer Link status text")
struct MixerLinkStatusTextTests {
    /// For the states that aren't down, which never ask for a problem's words.
    static let noWords: @Sendable (MixerLinkProblem) -> String = { _ in "" }
    static func held(to kind: NetworkInterface.Kind, _ label: String) -> MixerLinkPath {
        MixerLinkPath(interface: NetworkInterface(name: "en2", kind: kind, address: "10.0.0.2", netmask: "255.255.255.0", label: label))
    }
    static let wifi = held(to: .wifi, "Wi-Fi")

    @Test("Not connected names the Mixers the Link works with, without the WING where it isn't offered")
    func idleWithoutWing() {
        #expect(MixerLinkStatus.idle.settingsText(offering: MixerFamily.offered(wing: false), describing: Self.noWords)
            == "Not connected. Works with X Air (XR12/16/18, MR18) and X32/M32. Stems use USB Channel names.")
    }

    @Test("Not connected names the WING where it is offered")
    func idleWithWing() {
        #expect(MixerLinkStatus.idle.settingsText(offering: MixerFamily.offered(wing: true), describing: Self.noWords)
            == "Not connected. Works with X Air (XR12/16/18, MR18), X32/M32 and WING. Stems use USB Channel names.")
    }

    @Test("Connected says what kind of Mixer the Link is on, from the model the Mixer gave",
          arguments: [("XR18", "Connected to an X Air · FOH (XR18) · Wi-Fi"),
                      ("X32", "Connected to an X32 · FOH (X32) · Wi-Fi"),
                      ("ngc-full", "Connected to a WING · FOH (WING) · Wi-Fi")])
    func up(model: String, text: String) {
        let identity = MixerIdentity(networkName: "FOH", model: model, firmware: "1.0")
        #expect(MixerLinkStatus.up(identity, path: Self.wifi).settingsText(describing: Self.noWords) == text)
    }

    @Test("Connected without a network name shows the model alone")
    func upWithoutName() {
        let identity = MixerIdentity(networkName: "", model: "XR18", firmware: "1.0")
        #expect(MixerLinkStatus.up(identity, path: Self.wifi).settingsText(describing: Self.noWords) == "Connected to an X Air · XR18 · Wi-Fi")
    }

    @Test("A WING shows its plain model name, not the code it reports; any other WING code reads as WING",
          arguments: [("ngc-full", "WING"), ("wing-rack", "WING Rack"), ("wing-compact", "WING Compact"), ("wing-bk", "WING")])
    func wingModel(code: String, name: String) {
        let identity = MixerIdentity(networkName: "FOH", model: code, firmware: "3.0")
        #expect(MixerLinkStatus.up(identity, path: Self.wifi).settingsText(describing: Self.noWords) == "Connected to a WING · FOH (\(name)) · Wi-Fi")
    }

    @Test("A WING with no network name shows its plain model name alone")
    func wingWithoutName() {
        let identity = MixerIdentity(networkName: "", model: "wing-rack", firmware: "3.0")
        #expect(MixerLinkStatus.up(identity, path: Self.wifi).settingsText(describing: Self.noWords) == "Connected to a WING · WING Rack · Wi-Fi")
    }

    @Test("Connected names the network the Link is held to, as Find Mixers labels it (#104)",
          arguments: [(NetworkInterface.Kind.wifi, "Wi-Fi", "Connected to an X Air · FOH (XR18) · Wi-Fi"),
                      (.wiredEthernet, "USB Ethernet", "Connected to an X Air · FOH (XR18) · USB Ethernet"),
                      (.wiredEthernet, "Ethernet", "Connected to an X Air · FOH (XR18) · Ethernet")])
    func upOnNetwork(kind: NetworkInterface.Kind, label: String, text: String) {
        let identity = MixerIdentity(networkName: "FOH", model: "XR18", firmware: "1.0")
        #expect(MixerLinkStatus.up(identity, path: Self.held(to: kind, label)).settingsText(describing: Self.noWords) == text)
    }

    @Test("Connected on an \"Other network\" leaves the network out (#104)")
    func upOnOtherNetwork() {
        let identity = MixerIdentity(networkName: "FOH", model: "XR18", firmware: "1.0")
        #expect(MixerLinkStatus.up(identity, path: Self.held(to: .other, "Other network")).settingsText(describing: Self.noWords)
            == "Connected to an X Air · FOH (XR18)")
    }

    @Test("Connected with the Link held to no network (a typed address) leaves the network out, rather than saying Wi-Fi (#104)",
          arguments: [("FOH", "XR18", "Connected to an X Air · FOH (XR18)"),
                      ("", "XR18", "Connected to an X Air · XR18"),
                      ("FOH", "X32", "Connected to an X32 · FOH (X32)"),
                      ("", "wing-rack", "Connected to a WING · WING Rack")])
    func upUnbound(name: String, model: String, text: String) {
        let identity = MixerIdentity(networkName: name, model: model, firmware: "1.0")
        #expect(MixerLinkStatus.up(identity, path: .unbound).settingsText(describing: Self.noWords) == text)
    }

    @Test("Connecting reads as before")
    func connecting() {
        #expect(MixerLinkStatus.connecting(host: "192.168.1.146").settingsText(describing: Self.noWords) == "Connecting to 192.168.1.146…")
    }

    @Test("Down says what the app words the problem as: ShowKit has no words of its own for it (#41)")
    func downUsesTheAppsWords() {
        let status = MixerLinkStatus.down(.noReply(host: "10.0.0.9"))
        #expect(status.settingsText { problem in
            if case .noReply(let host) = problem { "Nothing at \(host)" } else { "?" }
        } == "Nothing at 10.0.0.9")
    }
}
#endif
