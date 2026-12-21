import Testing
@testable import Telemetry

/// mixer_link_connected's model and firmware (#97): each is kept only when it is on an allowlist, so a name the
/// operator set on the Mixer can never be sent in either field. Anything else is sent as "other".
@Suite("Mixer model and firmware telemetry")
struct MixerModelTelemetryTests {
    @Test("mixer_link_connected carries exactly the family, the model and the firmware")
    func connectedProperties() {
        let event = TelemetryEvent.mixerLinkConnected(
            mixerFamily: "xAir", mixerModel: TelemetryMixerModel(reported: "XR18"), firmware: TelemetryFirmware(reported: "1.22"))
        #expect(event.name == "mixer_link_connected")
        #expect(event.properties == [
            "mixer_family": .string("xAir"), "mixer_model": .string("XR18"), "firmware": .string("1.22"),
        ])
    }

    @Test("An unknown model and firmware are sent as other, never left out")
    func connectedPropertiesOther() {
        let event = TelemetryEvent.mixerLinkConnected(
            mixerFamily: "x32", mixerModel: TelemetryMixerModel(reported: "FOH"), firmware: TelemetryFirmware(reported: "FOH"))
        #expect(event.properties == [
            "mixer_family": .string("x32"), "mixer_model": .string("other"), "firmware": .string("other"),
        ])
    }

    // MARK: Model

    @Test("Each code a Mixer reports is sent in its usual spelling",
          arguments: [
              ("XR18", "XR18"), ("XR16", "XR16"), ("XR12", "XR12"), ("MR18", "MR18"), ("MR12", "MR12"), ("X18", "X18"),
              ("X32", "X32"), ("X32RACK", "X32 Rack"), ("X32C", "X32 Compact"), ("X32P", "X32 Producer"),
              ("M32", "M32"), ("M32R", "M32R"), ("M32C", "M32C"),
              ("ngc-full", "WING"), ("wing-bk", "WING"), ("wing-rack", "WING Rack"), ("wing-compact", "WING Compact"),
          ])
    func knownModels(reported: String, sent: String) {
        #expect(TelemetryMixerModel(reported: reported).rawValue == sent)
    }

    @Test("A model is matched whatever its case, and a usual spelling is matched too",
          arguments: [("xr18", "XR18"), ("x32rack", "X32 Rack"), ("X32 Rack", "X32 Rack"), ("NGC-FULL", "WING"),
                      ("WING Compact", "WING Compact"), ("wing", "WING"), (" XR18\0", "XR18")])
    func caseInsensitive(reported: String, sent: String) {
        #expect(TelemetryMixerModel(reported: reported).rawValue == sent)
    }

    @Test("A name in the model field is sent as other, even when it holds a model's code",
          arguments: ["Eric's XR18", "XR18 FOH", "FOH", "Main Room", " Main", "XR99", "TEST", "", "X32-Rack", "XR18\nFOH",
                      "XR18,FOH"])
    func nameLikeModel(reported: String) {
        #expect(TelemetryMixerModel(reported: reported) == .other)
    }

    @Test("A long model is sent as other")
    func longModel() {
        #expect(TelemetryMixerModel(reported: String(repeating: "XR18", count: 500)) == .other)
    }

    @Test("A model that only looks like a code, in other scripts or with hidden characters, is sent as other",
          arguments: ["ＸＲ18", "XR１８", "XR18\u{200B}", "\u{202E}XR18", "Х32", "XR18\u{301}", "🎛️XR18"])
    func unicodeModel(reported: String) {
        #expect(TelemetryMixerModel(reported: reported) == .other)
    }

    @Test("Only the fixed list can be sent: every model's spelling is from the table, or other")
    func allowlist() {
        let sent = Set(TelemetryMixerModel.all.map(\.rawValue))
        #expect(sent == ["XR18", "XR16", "XR12", "MR18", "MR12", "X18", "X32", "X32 Rack", "X32 Compact", "X32 Producer",
                         "M32", "M32R", "M32C", "WING", "WING Rack", "WING Compact"])
    }

    // MARK: Firmware

    @Test("A version number is kept as it is",
          arguments: ["1.22", "1.26", "4.06", "3.1.1", "3.0", "V4.06", "v1.2.3", "12", "999.999.999"])
    func versionKept(reported: String) {
        #expect(TelemetryFirmware(reported: reported).rawValue == reported)
    }

    @Test("A WING's build string keeps only the version before its first dash")
    func wingBuild() {
        #expect(TelemetryFirmware(reported: "1.07.2-40-g1b1b292b:develop").rawValue == "1.07.2")
        #expect(TelemetryFirmware(reported: "3.1.1-0-gabcdef0").rawValue == "3.1.1")
    }

    @Test("Spaces and NULs around a version are trimmed")
    func trimmed() {
        #expect(TelemetryFirmware(reported: " 4.06\0").rawValue == "4.06")
    }

    @Test("Anything that isn't a version number is sent as other",
          arguments: ["Main Room", "FOH", "", "-", "-1.22", "1.22 Main", "12 Main", "Main-1.22", "1.", ".1", "1..2",
                      "1.2.3.4.5", "1234.1", "1.2345", "vv1.2", "1,22", "123,3.1.1", "1.22+build", "1.22_x", "x1.22"])
    func notAVersion(reported: String) {
        #expect(TelemetryFirmware(reported: reported) == .other)
    }

    @Test("Digits from other scripts are sent as other",
          arguments: ["١.٢", "１.２２", "4.0६", "1.22\u{200B}", "1.2\u{301}"])
    func unicodeFirmware(reported: String) {
        #expect(TelemetryFirmware(reported: reported) == .other)
    }

    @Test("A long firmware is sent as other; the longest kept is 12 characters")
    func longFirmware() {
        #expect(TelemetryFirmware(reported: String(repeating: "1", count: 10_000)) == .other)
        #expect(TelemetryFirmware(reported: "v999.999.999").rawValue.count == 12)
        #expect(TelemetryFirmware(reported: "v999.999.999.999") == .other)
    }

    @Test("Four numeric groups are sent as other, so an IPv4 address can never be a firmware",
          arguments: ["192.168.1.20", "10.0.0.5", "v1.2.3.4", "999.999.999.999", "1.2.3.4", "10.0.0.5-x",
                      "10.0.0.5-x,ngc-full,S123,3.1.1", " 192.168.1.20\0"])
    func noIPv4(reported: String) {
        #expect(TelemetryFirmware(reported: reported) == .other)
    }
}
