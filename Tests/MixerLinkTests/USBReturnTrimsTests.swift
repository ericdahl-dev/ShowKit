#if canImport(Network)
import Foundation
import Testing

@testable import MixerLink

/// The X-Air's USB return trims, for setting them all to 0 dB and putting them back (SoundcheckPlayer #76).
@Suite("USB return trims")
struct USBReturnTrimsTests {
    @Test("What was changed survives being saved and read back, for a restore after a crash")
    func codable() throws {
        let trims = USBReturnTrims(channels: [1: -6, 16: 4.5], auxReturn: 0)
        #expect(try JSONDecoder().decode(USBReturnTrims.self, from: JSONEncoder().encode(trims)) == trims)
    }

    @Test("The X-Air driver reads every trim in dB, and writes only the listed ones")
    func xAirDriver() async throws {
        var state = FakeXAirMixer.State()
        // `rtntrim` is a float 0…1 for -18…+18 dB (Patrick-Gilles Maillot, XAirSetSceneParse.c).
        state.channels[0].usbTrim = 0      // -18 dB
        state.channels[1].usbTrim = 1      // +18 dB
        state.channels[2].usbTrim = 0.25   // -9 dB
        state.auxReturn.usbTrim = 0.75     // +9 dB
        let mixer = try await FakeXAirMixer(state)
        let driver = XAirDriver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)

        let read = try await driver.usbTrims()
        #expect(read.channels.count == 16)
        #expect(read.channels[1] == -18 && read.channels[2] == 18 && read.channels[3] == -9 && read.channels[4] == 0)
        #expect(read.auxReturn == 9)

        await driver.setUSBTrims(USBReturnTrims(channels: [1: 0, 2: 0], auxReturn: 0))
        #expect(await eventually { mixer.writes.count == 3 })
        #expect(Set(mixer.writes.map(\.address)) == ["/ch/01/preamp/rtntrim", "/ch/02/preamp/rtntrim", "/rtn/aux/preamp/rtntrim"],
                "only the listed trims: nothing else, and never a preamp gain")
        let after = try await driver.usbTrims()
        #expect(after.channels[1] == 0 && after.channels[2] == 0 && after.channels[3] == -9 && after.auxReturn == 0)

        await driver.setUSBTrims(read)
        #expect(try await driver.usbTrims() == read)
    }

    @Test("A trim between steps reads as its nearest 0.25 dB step")
    func steps() async throws {
        var state = FakeXAirMixer.State()
        state.channels[0].usbTrim = 0.5 + 0.0001
        let mixer = try await FakeXAirMixer(state)
        let driver = XAirDriver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)
        #expect(try await driver.usbTrims().channels[1] == 0)
    }
}
#endif
