#if canImport(Network)
import Foundation
import MixerLink
import Testing

/// The Mixer Link with its default driver over real loopback UDP, for what an in-memory driver can't show: the
/// connection itself coming back after the Mixer restarts.
@MainActor
@Suite("Mixer Link end to end")
struct MixerLinkEndToEndTests {
    @Test("After the Mixer is switched off and on again, the Link comes back by itself with the Sources read again")
    func powerCycle() async throws {
        var state = FakeXAirMixer.State()
        state.channels[0] = .init(name: "Kick", color: 1)
        state.usbRouting = XAirDriverTests.defaultRouting   // answered, so no read waits out its timeout
        let mixer = try await FakeXAirMixer(state)
        // Connecting asks the Mixer about 100 things one after another, and on a busy Mac one answer can come after the
        // timeout (#464): that connect fails and the Link keeps trying (#1209). So wait for the Link to come up rather
        // than check at once (ShowRecorder #1215). Noticing the power-off takes one timeout.
        let link = MixerLinkController(timeout: Loopback.mixedTimeout, renewEvery: .milliseconds(100))
        await link.connect(to: "127.0.0.1:\(mixer.port)", usbChannelCount: 18)
        #expect(await eventually(30) { link.sources[safe: 0]?.name == "Kick" }, "\(link.status)")

        mixer.powerOff()
        #expect(await eventually(30) { if case .down = link.status { true } else { false } })
        mixer.update { $0.channels[0].name = "Bass Drum" }
        try await mixer.powerOn()

        #expect(await eventually(30) { link.sources[safe: 0]?.name == "Bass Drum" })
        mixer.rename(channel: 2, to: "Snare")
        #expect(await eventually(30) { link.sources[safe: 1]?.name == "Snare" })
    }

    /// With the Link already down at power-off, nothing waits between the power-off and the power-on, as when the
    /// connect failed on a busy CI runner. The fake's first try to listen on its port again then often fails
    /// (EADDRINUSE); it used to wait forever for that listener, and the package tests ran into their 40-minute limit
    /// (ShowRecorder #1215).
    @Test("Switched off and on again at once while the Link keeps trying, the Mixer answers again and the Link comes up")
    func powerCycleAtOnce() async throws {
        var state = FakeXAirMixer.State()
        state.channels[0] = .init(name: "Kick", color: 1)
        state.usbRouting = XAirDriverTests.defaultRouting
        state.answers = false   // the connect fails, and the Link keeps trying (#1209)
        let mixer = try await FakeXAirMixer(state)
        let link = MixerLinkController(timeout: .seconds(1), renewEvery: .milliseconds(100))
        await link.connect(to: "127.0.0.1:\(mixer.port)", usbChannelCount: 18)
        #expect(await eventually(30) { if case .down = link.status { true } else { false } })

        mixer.powerOff()
        mixer.update { $0.answers = true }
        try await mixer.powerOn()

        #expect(await eventually(30) { link.sources[safe: 0]?.name == "Kick" }, "\(link.status)")
    }
}
#endif
