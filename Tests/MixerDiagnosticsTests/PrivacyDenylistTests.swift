import Testing

@testable import MixerDiagnostics

/// The privacy denylist (#71): addresses whose values are dropped from the report, not masked.
@Suite("Privacy denylist")
struct PrivacyDenylistTests {
    @Test("Behringer addresses under /-prefs are denied, with or without a leading slash")
    func prefs() {
        #expect(PrivacyDenylist.isDenied(oscAddress: "/-prefs/name"))
        #expect(PrivacyDenylist.isDenied(oscAddress: "-prefs/lan/mode"))
        #expect(PrivacyDenylist.isDenied(oscAddress: "/-prefs"))
        #expect(!PrivacyDenylist.isDenied(oscAddress: "/-stat/solo"))
    }

    @Test("Any path segment that names network or secret data is denied, in any case")
    func segments() {
        for segment in ["ip", "addr", "mask", "gateway", "dns", "ssid", "key", "pass", "password", "psk", "mac", "serial"] {
            #expect(PrivacyDenylist.isDenied(oscAddress: "/config/\(segment)/0"), "\(segment)")
            #expect(PrivacyDenylist.isDenied(oscAddress: "config/\(segment.uppercased())"), "\(segment)")
        }
    }

    @Test("Only whole segments match: keysrc, ipad and masked pass")
    func wholeSegments() {
        for address in ["/ch/01/dyn/keysrc", "/ch/01/gate/keysrc", "/ipad", "/fx/1/masked", "/bus/01/mix/on",
                        "/ch/01/config/name", "node", "/xinfo", "/status", "/"] {
            #expect(!PrivacyDenylist.isDenied(oscAddress: address), "\(address)")
        }
    }

    @Test("WING network nodes under /cfg are denied; other /cfg nodes pass")
    func wingConfig() {
        for address in ["/cfg/net/mode", "/cfg/lan/dhcp", "/cfg/wlan/on", "/cfg/network", "/cfg/eth/speed", "/cfg/ip"] {
            #expect(PrivacyDenylist.isDenied(oscAddress: address), "\(address)")
        }
        #expect(!PrivacyDenylist.isDenied(oscAddress: "/cfg/clock/rate"))
        // A segment named net outside /cfg is not a WING network node.
        #expect(!PrivacyDenylist.isDenied(oscAddress: "/ch/1/net"))
    }

    @Test("Soundcraft Ui keys with a sensitive dotted part are denied")
    func uiKeys() {
        for key in ["settings.wifi.ssid", "settings.ip", "net.mask", "net.gateway", "wlan.pass", "admin.pwd", "remote.key",
                    "hw.mac", "settings.wifiPassword", "net.SSID"] {
            #expect(PrivacyDenylist.isDenied(uiKey: key), "\(key)")
        }
        for key in ["settings.network", "settings.network.mode", "misc.devicename"] {
            #expect(PrivacyDenylist.isDenied(uiKey: key), "\(key)")
        }
        for key in ["i.0.mix", "i.0.keysrc", "m.mix", "settings.ipad", "var.mtk.rec"] {
            #expect(!PrivacyDenylist.isDenied(uiKey: key), "\(key)")
        }
    }

    @Test("The combined check denies what either rule denies")
    func combined() {
        #expect(PrivacyDenylist.isDenied("/-prefs/name"))
        #expect(PrivacyDenylist.isDenied("settings.wifi.ssid"))
        #expect(!PrivacyDenylist.isDenied("/ch/01/mix/fader"))
        #expect(!PrivacyDenylist.isDenied("i.0.mix"))
    }
}
