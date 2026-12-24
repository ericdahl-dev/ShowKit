#if canImport(Network)
import Foundation
import MixerLink
import OSC
import Testing

/// The words ShowKit puts in `MixerLinkProblem.other` (#104's text pass): "Mixer" with a capital, as everywhere else
/// the app names it, and an incomplete reply says what to do.
@Suite("Mixer problem text")
struct MixerProblemTextTests {
    static func xAir(_ mixer: FakeXAirMixer) -> XAirDriver {
        XAirDriver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)
    }

    /// The `.other` text `body` throws, or nil when it throws something else or nothing.
    static func otherText<T>(_ body: () async throws(MixerLinkProblem) -> T) async -> String? {
        do {
            _ = try await body()
            return nil
        } catch {
            if case .other(let text) = error { return text }
            return nil
        }
    }

    @Test("A channel the Mixer doesn't have, read or named")
    func noSuchChannel() async throws {
        let mixer = try await FakeXAirMixer()
        let driver = Self.xAir(mixer)
        #expect(await Self.otherText { () async throws(MixerLinkProblem) in try await driver.channelName(99) }
            == "This Mixer has no input channel 99")
        #expect(await Self.otherText { () async throws(MixerLinkProblem) in try await driver.setChannelName("Kick", of: 99) }
            == "This Mixer has no input channel 99")
        #expect(mixer.writes.isEmpty, "nothing is sent for a channel the Mixer doesn't have")
    }

    @Test("What a WING can't do from here")
    func wingCantDoIt() async throws {
        let wing = try await FakeWing()
        let driver = DetectingMixerDriver(host: "127.0.0.1", candidates: [.init(family: .wing, port: wing.port)],
                                          timeout: Loopback.replyTimeout)
        _ = try await driver.identify()

        #expect(await Self.otherText { () async throws(MixerLinkProblem) in try await driver.channelName(1) }
            == "This Mixer's channel names can't be read or set from here")
        #expect(await Self.otherText { () async throws(MixerLinkProblem) in try await driver.usbReturns() }
            == "This Mixer's inputs can't be switched to USB from here")
        #expect(await Self.otherText { () async throws(MixerLinkProblem) in try await driver.usbTrims() }
            == "This Mixer's USB trims can't be set from here")
        #expect(await Self.otherText { () async throws(MixerLinkProblem) in try await driver.readUSBRouting() }
            == "This Mixer's USB routing can't be read or set from here")
    }

    @Test("An X Air or X32 whose /xinfo reply is incomplete")
    func incompleteXinfo() async throws {
        var state = FakeXAirMixer.State()
        state.set["/xinfo"] = .string("x")
        let mixer = try await FakeXAirMixer(state)   // kept: the fake stops listening once released
        let driver = Self.xAir(mixer)
        #expect(await Self.otherText { () async throws(MixerLinkProblem) in try await driver.identify() }
            == "The Mixer's reply was incomplete. Try connecting again.")
        #expect(mixer.queries.contains("/xinfo"))
    }

    @Test("A WING whose reply to the knock is incomplete")
    func incompleteWingKnock() async throws {
        var state = FakeWing.State()
        state.identity = "WING,0.0.0.0"
        let wing = try await FakeWing(state)
        let driver = WingDriver(endpoint: MixerEndpoint(host: "127.0.0.1", port: wing.port), oscPort: wing.oscPort,
                                timeout: Loopback.replyTimeout)
        #expect(await Self.otherText { () async throws(MixerLinkProblem) in try await driver.identify() }
            == "The WING's reply was incomplete. Try connecting again.")
    }
}
#endif
