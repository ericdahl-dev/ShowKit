#if canImport(Network)
import AutoGain
import Foundation
import MixerLink
import Telemetry
import Testing

/// Usage events from the Mixer Link (ADR 0007, #1026): mixer_link_connected once per connection, with the Mixer
/// family, model and firmware (#97) and nothing about its name, never when the Link's own renewals bring a dropped Link
/// back up.
@MainActor
@Suite("Mixer Link telemetry")
struct MixerLinkTelemetryTests {
    func session(_ driver: FakeMixerDriver, sent: @escaping (TelemetryEvent) -> Void) -> MixerSession {
        let link = MixerLinkController(renewEvery: .milliseconds(10), makeDriver: { _, _ in driver })
        let store = UserDefaults(suiteName: "MixerLinkTelemetryTests-\(UUID().uuidString)")!
        store.set("10.0.0.20", forKey: "mixerAddress")
        let session = MixerSession(link: link, store: store, network: { nil })
        session.sendEvent = sent
        return session
    }

    /// mixer_link_connected for an XR18 on firmware 1.22, as `FakeMixerDriver` answers by default.
    static let xr18 = TelemetryEvent.mixerLinkConnected(
        mixerFamily: "xAir", mixerModel: TelemetryMixerModel(reported: "XR18"), firmware: TelemetryFirmware(reported: "1.22"))

    @Test("Connecting sends mixer_link_connected once, with the Mixer's family, model and firmware and nothing about its name")
    func connectedOnce() async {
        var sent: [TelemetryEvent] = []
        let session = session(FakeMixerDriver()) { sent.append($0) }
        await session.ready(interfaceName: "XR18", usbChannelCount: 18)
        #expect(sent == [Self.xr18])
        #expect(sent.first?.properties == [
            "mixer_family": .string("xAir"), "mixer_model": .string("XR18"), "firmware": .string("1.22"),
        ])
    }

    @Test("An X32 Rack is sent as its family, its model in the usual spelling and its firmware")
    func x32() async {
        var state = FakeMixerDriver.State()
        state.identity = MixerIdentity(networkName: "FOH", model: "X32RACK", firmware: "4.06")
        var sent: [TelemetryEvent] = []
        let session = session(FakeMixerDriver(state)) { sent.append($0) }
        await session.ready(interfaceName: "X-USB", usbChannelCount: 32)
        #expect(sent.map(\.properties) == [[
            "mixer_family": .string("x32"), "mixer_model": .string("X32 Rack"), "firmware": .string("4.06"),
        ]])
    }

    @Test("A Mixer whose name is set to look like a model or a version sends neither: the name is never read")
    func nameNeverSent() async {
        var state = FakeMixerDriver.State()
        state.identity = MixerIdentity(networkName: "Eric's XR18 1.22", model: "XR18", firmware: "1.22")
        var sent: [TelemetryEvent] = []
        let session = session(FakeMixerDriver(state)) { sent.append($0) }
        await session.ready(interfaceName: "XR18", usbChannelCount: 18)
        #expect(sent == [Self.xr18])
        for case .string(let value) in sent.flatMap(\.properties.values) { #expect(!value.contains("Eric")) }
    }

    @Test("A model or firmware field holding a name is sent as other")
    func nameInFields() async {
        var state = FakeMixerDriver.State()
        state.identity = MixerIdentity(networkName: "FOH", model: "Eric's XR18", firmware: "Main Room")
        var sent: [TelemetryEvent] = []
        let session = session(FakeMixerDriver(state)) { sent.append($0) }
        await session.ready(interfaceName: "XR18", usbChannelCount: 18)
        #expect(sent.map(\.properties) == [[
            "mixer_family": .string("xAir"), "mixer_model": .string("other"), "firmware": .string("other"),
        ]])
    }

    @Test("A WING named with commas keeps the name whole: its model and firmware are sent, never its name or serial (#106)",
          arguments: ["WING,10.0.0.5,FOH, Main,ngc-full,123,3.1.1", "WING,10.0.0.5,Desk A,1.22,ngc-full,S1234,3.1.1",
                      "WING,10.0.0.5,A,B,C,D,ngc-full,S1,3.1.1"])
    func wingCommaName(reply: String) throws {
        let identity = try #require(MixerProbe.wing.identity(Array(reply.utf8)))
        #expect(identity.networkName.contains(","), "the whole name stays in the network name, which is never sent")
        let model = TelemetryMixerModel(reported: identity.model)
        let firmware = TelemetryFirmware(reported: identity.firmware)
        #expect(model.rawValue == "WING")
        #expect(firmware.rawValue == "3.1.1")
    }

    @Test("What a name's commas used to shift into the model field is still sent as other",
          arguments: [" Main", "1.22", "B", "Desk A", "S1234", "10.0.0.5"])
    func shiftedModel(field: String) {
        #expect(TelemetryMixerModel(reported: field) == .other)
    }

    @Test("What a name's commas used to shift into the firmware field is still sent as other",
          arguments: ["123,3.1.1", "S1234,3.1.1", "C,D,ngc-full,S1,3.1.1", "10.0.0.5-x,ngc-full,S123,3.1.1", "10.0.0.5-x",
                      "10.0.0.5", "S1234"])
    func shiftedFirmware(field: String) {
        #expect(TelemetryFirmware(reported: field) == .other)
    }

    @Test("A WING named to put an address where the firmware was keeps it in the name; an address as firmware is other")
    func wingAddressInFirmware() throws {
        // The name "FOH,ngc-full,S1,10.0.0.5-x" once shifted the fields so the firmware field read "10.0.0.5-x,…". Read
        // from both ends (#106), it is all name, and the firmware is the last field.
        let reply = "WING,10.0.0.5,FOH,ngc-full,S1,10.0.0.5-x,ngc-full,S123,3.1.1"
        let identity = try #require(MixerProbe.wing.identity(Array(reply.utf8)))
        #expect(identity.networkName == "FOH,ngc-full,S1,10.0.0.5-x")
        #expect(TelemetryFirmware(reported: identity.firmware).rawValue == "3.1.1")
        #expect(TelemetryMixerModel(reported: identity.model).rawValue == "WING")
        // A reply whose own firmware field is the address, with its head before the first dash an address.
        let addressed = try #require(MixerProbe.wing.identity(Array("WING,10.0.0.5,FOH,ngc-full,S1,10.0.0.5-x".utf8)))
        #expect(addressed.firmware == "10.0.0.5-x")
        #expect(TelemetryFirmware(reported: addressed.firmware) == .other)
    }

    @Test("A WING's plain reply sends its model and the version from its build string")
    func wingReply() throws {
        let identity = try #require(MixerProbe.wing.identity(Array("WING,10.0.0.5,FOH,ngc-full,S1234,1.07.2-40-g1b1b292b:develop".utf8)))
        #expect(TelemetryMixerModel(reported: identity.model).rawValue == "WING")
        #expect(TelemetryFirmware(reported: identity.firmware).rawValue == "1.07.2")
    }

    @Test("Every model the Mixer Link reads as a real Mixer is on the telemetry list",
          arguments: ["XR18", "XR16", "XR12", "MR18", "X32", "X32RACK", "X32C", "X32P", "M32", "M32R", "M32C", "m32r",
                      "ngc-full", "wing-rack", "wing-compact", "wing-bk"])
    func everyKnownModel(model: String) {
        #expect(TelemetryMixerModel(reported: model) != .other)
    }

    @Test("Every firmware in the simulator's scenes is sent as its version",
          arguments: [("1.26", "1.26"), ("3.1.1", "3.1.1"), ("4.06", "4.06"), ("1.22", "1.22"), ("3.0", "3.0")])
    func sceneFirmware(reported: String, sent: String) {
        #expect(TelemetryFirmware(reported: reported).rawValue == sent)
    }

    @Test("A Link that drops and comes back on its own renewals sends nothing more")
    func renewalsDontCount() async {
        let driver = FakeMixerDriver()
        var sent: [TelemetryEvent] = []
        let session = session(driver) { sent.append($0) }
        await session.ready(interfaceName: "XR18", usbChannelCount: 18)

        driver.state.withLock { $0.problem = .networkUnreachable }
        #expect(await eventually { session.status == .down(.networkUnreachable) })
        driver.state.withLock { $0.problem = nil }
        #expect(await eventually { session.identity != nil })

        #expect(sent == [Self.xr18])
    }

    @Test("Connecting again on purpose is a new connection; a connect that fails sends mixer_link_failed, not connected")
    func eachConnection() async {
        let driver = FakeMixerDriver()
        var sent: [TelemetryEvent] = []
        let session = session(driver) { sent.append($0) }
        await session.ready(interfaceName: "XR18", usbChannelCount: 18)
        await session.connect()
        driver.state.withLock { $0.problem = .networkUnreachable }
        await session.connect()
        #expect(sent == [Self.xr18, Self.xr18, .mixerLinkFailed(reason: .networkUnavailable)])
    }
}
#endif
