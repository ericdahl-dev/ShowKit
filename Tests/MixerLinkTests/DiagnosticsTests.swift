import Darwin
import Foundation
import MixerLink
import Testing

// DIAGNOSTICS ONLY (ShowRecorder #1215, #1248, #1249): never merge. Measures file descriptors while the fakes serve.

enum Diag {
    static func limit() -> UInt64 {
        var r = rlimit()
        getrlimit(RLIMIT_NOFILE, &r)
        return r.rlim_cur
    }

    /// (open descriptors, of which sockets)
    static func fds() -> (Int, Int) {
        var open = 0, sockets = 0
        for fd in 0..<Int32(min(limit(), 20000)) {
            var s = stat()
            guard fstat(fd, &s) == 0 else { continue }
            open += 1
            if (s.st_mode & S_IFMT) == S_IFSOCK { sockets += 1 }
        }
        return (open, sockets)
    }

    static func log(_ text: String) {
        fputs("[diag] \(text)\n", stderr)
    }
}

@Suite("Diagnostics")
struct DiagnosticsTests {
    @Test("fd sampler")
    func sampler() async throws {
        Diag.log("limit=\(Diag.limit()) ncpu=\(ProcessInfo.processInfo.activeProcessorCount)")
        let thread = Thread {
            let start = Date()
            var peak = 0
            while true {
                let (open, sockets) = Diag.fds()
                if open > peak + 10 || Int(Date().timeIntervalSince(start)) % 5 == 0 {
                    peak = max(peak, open)
                    Diag.log("sample t=\(String(format: "%.1f", Date().timeIntervalSince(start))) open=\(open) sockets=\(sockets)")
                }
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
        thread.start()
    }

    @Test("WING knocks: descriptors per knock")
    func wingKnocks() async throws {
        let before = Diag.fds()
        do {
            let wing = try await FakeWing()
            let driver = WingDriver(endpoint: MixerEndpoint(host: "127.0.0.1", port: wing.port), oscPort: wing.oscPort, timeout: .seconds(20))
            var answered = 0
            for _ in 0..<50 { if (try? await driver.identify()) != nil { answered += 1 } }
            Diag.log("wingKnocks answered=\(answered)/50 before=\(before) after=\(Diag.fds())")
        }
        try await Task.sleep(for: .seconds(2))
        Diag.log("wingKnocks 2 s after the fake and the driver went away: \(Diag.fds())")
    }

    @Test("X-Air drivers: descriptors per driver")
    func xAirDrivers() async throws {
        let before = Diag.fds()
        do {
            let mixer = try await FakeXAirMixer()
            var answered = 0
            for _ in 0..<50 {
                let driver = XAirDriver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: .seconds(20))
                if (try? await driver.identify()) != nil { answered += 1 }
            }
            Diag.log("xAirDrivers answered=\(answered)/50 before=\(before) after=\(Diag.fds())")
        }
        try await Task.sleep(for: .seconds(2))
        Diag.log("xAirDrivers 2 s after the fake and the drivers went away: \(Diag.fds())")
    }

    @Test("Power off, then on at once")
    func powerCycleAtOnce() async throws {
        let mixer = try await FakeXAirMixer()
        let driver = XAirDriver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: .seconds(20))
        _ = try await driver.identify()
        for cycle in 1...20 {
            mixer.powerOff()
            let start = ContinuousClock.now
            let on = await withTaskGroup(of: Bool.self) { group in
                group.addTask { (try? await mixer.powerOn()) != nil }
                group.addTask { try? await Task.sleep(for: .seconds(15)); return false }
                let first = await group.next() ?? false
                group.cancelAll()
                return first
            }
            Diag.log("powerCycleAtOnce cycle=\(cycle) on=\(on) after=\(ContinuousClock.now - start)")
            if !on { break }
            let again = XAirDriver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: .seconds(20))
            Diag.log("powerCycleAtOnce cycle=\(cycle) identify=\((try? await again.identify()) != nil)")
        }
    }
}

@MainActor
@Suite("Diagnostics, Link")
struct DiagnosticsLinkTests {
    @Test("The power-cycle test's steps after a connect that failed")
    func powerCycleAfterFailedConnect() async throws {
        var state = FakeXAirMixer.State()
        state.channels[0] = .init(name: "Kick", color: 1)
        state.usbRouting = XAirDriverTests.defaultRouting
        state.answers = false
        let mixer = try await FakeXAirMixer(state)
        let link = MixerLinkController(timeout: .milliseconds(500), renewEvery: .milliseconds(100))
        await link.connect(to: "127.0.0.1:\(mixer.port)", usbChannelCount: 18)
        Diag.log("afterFailedConnect status=\(link.status) fds=\(Diag.fds())")
        try await Task.sleep(for: .seconds(3))
        Diag.log("afterFailedConnect 3 s of keepTrying: fds=\(Diag.fds())")
        mixer.update { $0.answers = true }

        mixer.powerOff()
        _ = await eventually(30) { if case .down = link.status { true } else { false } }
        mixer.update { $0.channels[0].name = "Bass Drum" }
        let start = ContinuousClock.now
        let on = await withTaskGroup(of: Bool.self) { group in
            group.addTask { (try? await mixer.powerOn()) != nil }
            group.addTask { try? await Task.sleep(for: .seconds(15)); return false }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        Diag.log("afterFailedConnect powerOn=\(on) after=\(ContinuousClock.now - start)")
        let back = await eventually(20) { link.sources[safe: 0]?.name == "Bass Drum" }
        Diag.log("afterFailedConnect back=\(back) status=\(link.status) fds=\(Diag.fds())")
    }

    @Test("A WING Link renewing every 100 ms: descriptors over 5 s")
    func wingLinkRenewals() async throws {
        let wing = try await FakeWing(WingLiveUpdatesTests.twoChannelWing())
        let oscPort = wing.oscPort
        let link = MixerLinkController(timeout: .seconds(10), renewEvery: .milliseconds(100)) { endpoint, timeout in
            WingDriver(endpoint: endpoint, oscPort: oscPort, timeout: timeout, rereadEvery: .zero)
        }
        let before = Diag.fds()
        await link.connect(to: "127.0.0.1:\(wing.port)", usbChannelCount: 2)
        try await Task.sleep(for: .seconds(5))
        Diag.log("wingLinkRenewals status=\(link.status) knocks=\(wing.queries.filter { $0 == "WING?" }.count) before=\(before) after=\(Diag.fds())")
    }
}
