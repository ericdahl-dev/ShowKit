#if canImport(Network)
import Darwin
import Foundation
import MixerLink
import Network
import Synchronization
import Testing

// DIAGNOSTICS ONLY (ShowRecorder #1215, #1248, #1249): never merge. Does a loopback UDP listener share its port with a
// client connection's local port, and does it then stop hearing new clients?

enum Diag {
    static func log(_ text: String) {
        fputs("[diag] \(text)\n", stderr)
    }

    static func localPort(_ connection: NWConnection) -> UInt16? {
        if case .hostPort(_, let port)? = connection.currentPath?.localEndpoint { return port.rawValue }
        return nil
    }
}

@MainActor
@Suite("Diagnostics: a reply that comes after the wait")
struct LateReplyTests {
    @Test("WING knock answered late, then asked again", arguments: 0..<5)
    func wingKnockLate(_ copy: Int) async throws {
        let wing = try await FakeWing(WingLiveUpdatesTests.twoChannelWing())
        wing.update { $0.knockReplyDelay = 0.6 }
        let quick = WingDriver(endpoint: MixerEndpoint(host: "127.0.0.1", port: wing.port), oscPort: wing.oscPort, timeout: .milliseconds(200))
        let first = (try? await quick.identify()) != nil
        try await Task.sleep(for: .seconds(1))   // the late reply has gone out to a closed port
        wing.update { $0.knockReplyDelay = 0 }
        var later: [Bool] = []
        for _ in 0..<5 {
            let patient = WingDriver(endpoint: MixerEndpoint(host: "127.0.0.1", port: wing.port), oscPort: wing.oscPort, timeout: .seconds(3))
            later.append((try? await patient.identify()) != nil)
        }
        let flows = DiagFlows.all.withLock { $0[wing.port] ?? [] }
        Diag.log("wingKnockLate[\(copy)] first=\(first) later=\(later) knocksHeard=\(wing.queries.filter { $0 == "WING?" }.count) flows=\(flows)")
        #expect(later.allSatisfy { $0 })
    }

    @Test("WING Link whose first knock is answered late", arguments: 0..<5)
    func wingLinkLate(_ copy: Int) async throws {
        let wing = try await FakeWing(WingLiveUpdatesTests.twoChannelWing())
        wing.update { $0.knockReplyDelay = 0.8 }
        let oscPort = wing.oscPort
        let link = MixerLinkController(timeout: .milliseconds(300), renewEvery: .milliseconds(100)) { endpoint, timeout in
            WingDriver(endpoint: endpoint, oscPort: oscPort, timeout: timeout, rereadEvery: .zero)
        }
        await link.connect(to: "127.0.0.1:\(wing.port)", usbChannelCount: 2)
        let atOnce = link.status
        try await Task.sleep(for: .seconds(1))
        wing.update { $0.knockReplyDelay = 0 }
        let up = await eventually(15) { link.sources.first?.name == "Kick" }
        Diag.log("wingLinkLate[\(copy)] atOnce=\(atOnce) up=\(up) status=\(link.status) knocksHeard=\(wing.queries.filter { $0 == "WING?" }.count)")
        #expect(up)
    }

    @Test("X-Air answered late, then asked again", arguments: 0..<5)
    func xAirLate(_ copy: Int) async throws {
        let mixer = try await FakeXAirMixer()
        mixer.update { $0.replyDelay = 0.6 }
        var first = false
        do {
            let quick = XAirDriver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: .milliseconds(200))
            first = (try? await quick.identify()) != nil
        }
        try await Task.sleep(for: .seconds(1))
        mixer.update { $0.replyDelay = 0 }
        var later: [Bool] = []
        for _ in 0..<5 {
            let patient = XAirDriver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: .seconds(3))
            later.append((try? await patient.identify()) != nil)
        }
        Diag.log("xAirLate[\(copy)] first=\(first) later=\(later) heard=\(mixer.queries.count)")
        #expect(later.allSatisfy { $0 })
    }

    @Test("X-Air Link whose first answers come late, then the power cycle", arguments: 0..<24)
    func xAirLinkLate(_ copy: Int) async throws {
        var state = FakeXAirMixer.State()
        state.channels[0] = .init(name: "Kick", color: 1)
        state.usbRouting = XAirDriverTests.defaultRouting
        state.replyDelay = 0.8
        state.diagRefusesLateFlows = copy % 2 == 0
        let mixer = try await FakeXAirMixer(state)
        let link = MixerLinkController(timeout: .milliseconds(300), renewEvery: .milliseconds(100))
        await link.connect(to: "127.0.0.1:\(mixer.port)", usbChannelCount: 18)
        let atOnce = link.status
        try await Task.sleep(for: .seconds(1))
        mixer.update { $0.replyDelay = 0 }
        let up = await eventually(15) { link.sources[safe: 0]?.name == "Kick" }
        Diag.log("xAirLinkLate[\(copy)] atOnce=\(atOnce) up=\(up) status=\(link.status) heard=\(mixer.queries.count)")

        // The power cycle test's steps, with the Link down at power-off as in run 43502838420.
        mixer.update { $0.replyDelay = 0.8 }
        try await Task.sleep(for: .seconds(1))
        let before = link.status
        mixer.powerOff()
        mixer.update { $0.replyDelay = 0; $0.channels[0].name = "Bass Drum" }
        let on = await withTaskGroup(of: Bool.self) { group in
            group.addTask { (try? await mixer.powerOn()) != nil }
            group.addTask { try? await Task.sleep(for: .seconds(20)); return false }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        let back = await eventually(15) { link.sources[safe: 0]?.name == "Bass Drum" }
        Diag.log("xAirLinkLate[\(copy)] refuses=\(copy % 2 == 0) beforePowerOff=\(before) powerOn=\(on) back=\(back) status=\(link.status)")
        #expect(up && on && back)
    }
}
#endif
