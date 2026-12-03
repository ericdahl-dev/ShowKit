#if canImport(Network)
import Foundation
import MixerLink
import Testing

// DIAGNOSTICS ONLY (ShowRecorder #1215): never merge. Red/green check of the fake X-Air listening again on its port.

enum Diag {
    static func log(_ text: String) {
        fputs("[diag] \(text)\n", stderr)
    }
}

@MainActor
@Suite("Load: main actor")
struct MainActorLoadTests {
    @Test("Blocks the main actor for 10 ms", arguments: 0..<1500)
    func block(_ index: Int) {
        Thread.sleep(forTimeInterval: 0.01)
    }
}

@Suite("Load: pool")
struct PoolLoadTests {
    @Test("Burns a pool thread for 400 ms", arguments: 0..<120)
    func burn(_ index: Int) {
        let end = Date().addingTimeInterval(0.4)
        var x = 0.0
        while Date() < end { x += sin(x + 1) }
    }
}

@MainActor
@Suite("Diagnostics: power cycle at once")
struct PowerCycleAtOnceTests {
    /// The planned regression test. Odd copies listen once only, as the fake did before; a failed listen then throws
    /// here where the old fake waited forever.
    @Test("Late answers on their way at power-off", arguments: 0..<24)
    func lateAnswers(_ copy: Int) async throws {
        var state = FakeXAirMixer.State()
        state.channels[0] = .init(name: "Kick", color: 1)
        state.usbRouting = XAirDriverTests.defaultRouting
        state.diagListenAttempts = copy % 2 == 0 ? 200 : 1
        let mixer = try await FakeXAirMixer(state)
        let link = MixerLinkController(timeout: .milliseconds(300), renewEvery: .milliseconds(100))
        await link.connect(to: "127.0.0.1:\(mixer.port)", usbChannelCount: 18)
        let up = await eventually(30) { link.sources[safe: 0]?.name == "Kick" }
        mixer.update { $0.replyDelay = 0.8 }
        let down = await eventually(30) { if case .down = link.status { true } else { false } }
        mixer.powerOff()
        mixer.update { $0.replyDelay = 0; $0.channels[0].name = "Bass Drum" }
        var on = true
        do { try await mixer.powerOn() } catch { on = false }
        let back = on ? await eventually(30) { link.sources[safe: 0]?.name == "Bass Drum" } : false
        Diag.log("lateAnswers[\(copy)] retries=\(copy % 2 == 0) up=\(up) down=\(down) powerOn=\(on) back=\(back)")
    }

    /// Closer to CI run 43502838420: the first connect fails, the Link keeps trying, no answer is late.
    @Test("First connect failed, the Link keeps trying", arguments: 0..<24)
    func connectFailed(_ copy: Int) async throws {
        var state = FakeXAirMixer.State()
        state.channels[0] = .init(name: "Kick", color: 1)
        state.usbRouting = XAirDriverTests.defaultRouting
        state.answers = false
        state.diagListenAttempts = 1
        let mixer = try await FakeXAirMixer(state)
        let link = MixerLinkController(timeout: .milliseconds(300), renewEvery: .milliseconds(100))
        await link.connect(to: "127.0.0.1:\(mixer.port)", usbChannelCount: 18)
        try await Task.sleep(for: .milliseconds(100 * (copy % 6)))
        mixer.powerOff()
        _ = await eventually(30) { if case .down = link.status { true } else { false } }
        mixer.update { $0.answers = true; $0.channels[0].name = "Bass Drum" }
        var on = true
        do { try await mixer.powerOn() } catch { on = false }
        let back = on ? await eventually(30) { link.sources[safe: 0]?.name == "Bass Drum" } : false
        Diag.log("connectFailed[\(copy)] powerOn=\(on) back=\(back)")
    }
}
#endif
