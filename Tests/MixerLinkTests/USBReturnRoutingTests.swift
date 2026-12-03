#if canImport(Network)
import Foundation
import Testing

@testable import MixerLink

/// Switching a Take's inputs to USB for a virtual soundcheck, and putting back what was there (SoundcheckPlayer #8).
@Suite("USB return routing")
struct USBReturnRoutingTests {
    static let read = USBReturnRouting(channels: Dictionary(uniqueKeysWithValues: (1...16).map { ($0, $0 == 5) }), auxReturn: false)

    @Test("USB 1-16 return to channels 1-16, and 17-18 to the aux return")
    func inputs() {
        #expect(USBReturnRouting.xAirInput(ofUSBChannel: 1) == .channel(1))
        #expect(USBReturnRouting.xAirInput(ofUSBChannel: 16) == .channel(16))
        #expect(USBReturnRouting.xAirInput(ofUSBChannel: 17) == .auxReturn)
        #expect(USBReturnRouting.xAirInput(ofUSBChannel: 18) == .auxReturn)
        #expect(USBReturnRouting.xAirInput(ofUSBChannel: 19) == nil)
    }

    @Test("Switching writes only the inputs not on USB already")
    func switchingOn() {
        let change = Self.read.switchingOn(usbChannels: [1, 2, 5, 17, 18])
        #expect(change == USBReturnRouting(channels: [1: true, 2: true], auxReturn: true), "channel 5 was on USB already")
        #expect(Self.read.switchingOn(usbChannels: [5]).isEmpty)
    }

    @Test("Restoring puts back exactly what was read, for the inputs the switch touched")
    func restoring() {
        let change = Self.read.switchingOn(usbChannels: [1, 2, 17])
        #expect(Self.read.restoring(change) == USBReturnRouting(channels: [1: false, 2: false], auxReturn: false))
        let unread = USBReturnRouting()
        #expect(unread.restoring(USBReturnRouting(channels: [3: true])) == USBReturnRouting(channels: [3: false]))
    }

    @Test("The summary names the inputs the operator is asked about")
    func summary() {
        #expect(USBReturnRouting(channels: [1: true, 2: true, 3: true, 4: true, 7: true], auxReturn: true).summary
            == "Channels 1-4, 7 and the aux return")
        #expect(USBReturnRouting(channels: [3: true]).summary == "Channel 3")
        #expect(USBReturnRouting(auxReturn: true).summary == "The aux return")
        #expect(USBReturnRouting().summary == "Nothing")
    }

    @Test("What was changed survives being saved and read back, for a restore after a crash")
    func codable() throws {
        let change = USBReturnRouting(channels: [1: true, 16: true], auxReturn: true)
        #expect(try JSONDecoder().decode(USBReturnRouting.self, from: JSONEncoder().encode(change)) == change)
    }

    @Test("The X-Air driver reads every switch, writes only the listed inputs, and restore puts them back")
    func xAirDriver() async throws {
        var state = FakeXAirMixer.State()
        state.channels[4].usbReturn = 1   // channel 5 on USB already
        let mixer = try await FakeXAirMixer(state)
        let driver = XAirDriver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)

        let read = try await driver.usbReturns()
        #expect(read == Self.read)

        let change = read.switchingOn(usbChannels: Set(1...18))
        await driver.setUSBReturns(change)
        #expect(await eventually { mixer.writes.count == 16 })
        #expect(!mixer.writes.contains { $0.address == "/ch/05/preamp/rtnsw" }, "channel 5 was left alone")
        #expect(mixer.writes.contains { $0.address == "/rtn/aux/preamp/rtnsw" && $0.value == .int(1) })
        #expect(try await driver.usbReturns() == USBReturnRouting(channels: Dictionary(uniqueKeysWithValues: (1...16).map { ($0, true) }), auxReturn: true))

        await driver.setUSBReturns(read.restoring(change))
        #expect(await eventually { mixer.writes.count == 32 })
        #expect(try await driver.usbReturns() == read)
    }
}
#endif
