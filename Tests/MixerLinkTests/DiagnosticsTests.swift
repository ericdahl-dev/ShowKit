import Darwin
import Foundation
import MixerLink
import Testing

// DIAGNOSTICS ONLY (ShowRecorder #1215, #1248, #1249): never merge. A synthetic load like ShowRecorder's old test run
// (a main actor busy for about 30 s, a full thread pool), with many copies of the flaky tests and a dump when one fails.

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

    static let start = Date()
    static var t: String { String(format: "t=%.1f", Date().timeIntervalSince(start)) }

    static func summary(_ queries: [String]) -> String {
        var counts: [String: Int] = [:]
        for query in queries { counts[query, default: 0] += 1 }
        return counts.sorted { $0.key < $1.key }.map { "\($0.key)x\($0.value)" }.joined(separator: " ")
    }
}

@MainActor
@Suite("Load: main actor")
struct MainActorLoadTests {
    @Test("Blocks the main actor for 10 ms", arguments: 0..<3000)
    func block(_ index: Int) {
        Thread.sleep(forTimeInterval: 0.01)
    }
}

@Suite("Load: pool")
struct PoolLoadTests {
    @Test("Burns a pool thread for 400 ms", arguments: 0..<240)
    func burn(_ index: Int) {
        let end = Date().addingTimeInterval(0.4)
        var x = 0.0
        while Date() < end { x += sin(x + 1) }
    }
}

@Suite("Diagnostics")
struct DiagnosticsTests {
    @Test("fd sampler")
    func sampler() async throws {
        Diag.log("limit=\(Diag.limit()) ncpu=\(ProcessInfo.processInfo.activeProcessorCount) \(Diag.t)")
        let thread = Thread {
            while true {
                let (open, sockets) = Diag.fds()
                Diag.log("sample \(Diag.t) open=\(open) sockets=\(sockets)")
                Thread.sleep(forTimeInterval: 5)
            }
        }
        thread.start()
    }
}

@MainActor
@Suite("Diagnostics: copies of the flaky tests")
struct FlakyCopiesTests {
    @Test("WING rename through the Link (#1248)", arguments: 0..<25)
    func renameReachesTheLink(_ copy: Int) async throws {
        let wing = try await FakeWing(WingLiveUpdatesTests.twoChannelWing())
        let oscPort = wing.oscPort
        let link = MixerLinkController(timeout: Loopback.replyTimeout, renewEvery: .milliseconds(100)) { endpoint, timeout in
            WingDriver(endpoint: endpoint, oscPort: oscPort, timeout: timeout, rereadEvery: .zero)
        }
        let began = Diag.t
        await link.connect(to: "127.0.0.1:\(wing.port)", usbChannelCount: 2)
        let connected = link.sources.first?.name == "Kick"
        if !connected {
            Diag.log("rename[\(copy)] CONNECT FAILED began \(began) now \(Diag.t) ports=\(wing.port)/\(wing.oscPort) status=\(link.status) queries=\(Diag.summary(wing.queries))")
        }
        wing.rename(source: "LCL/1", to: "Kick In")
        let renamed = await eventually(30) { link.sources.first?.name == "Kick In" }
        if !renamed {
            Diag.log("rename[\(copy)] NEVER RENAMED \(Diag.t) ports=\(wing.port)/\(wing.oscPort) status=\(link.status) sources=\(link.sources.map(\.name)) queries=\(Diag.summary(wing.queries)) fds=\(Diag.fds())")
            let probe = WingDriver(endpoint: MixerEndpoint(host: "127.0.0.1", port: wing.port), oscPort: oscPort, timeout: .seconds(5))
            let identity = try? await probe.identify()
            let sources = try? await probe.sources(usbChannelCount: 2)
            Diag.log("rename[\(copy)] fresh probe: identity=\(String(describing: identity)) sources=\(String(describing: sources?.map(\.name))) queries=\(Diag.summary(wing.queries))")
        } else if !connected {
            Diag.log("rename[\(copy)] came up later \(Diag.t)")
        }
        #expect(connected && renamed)
    }

    @Test("WING that answers no OSC: the Link comes up", arguments: 0..<25)
    func linkUpWithGenericNames(_ copy: Int) async throws {
        let wing = try await FakeWing(.init(answersOSC: false, unansweredKnocks: 3))
        let oscPort = wing.oscPort
        let link = MixerLinkController(timeout: .milliseconds(300), renewEvery: .milliseconds(100)) { endpoint, timeout in
            WingDriver(endpoint: endpoint, oscPort: oscPort, timeout: timeout)
        }
        let began = Diag.t
        await link.connect(to: "127.0.0.1:\(wing.port)", usbChannelCount: 48)
        let up = await eventually(30) { link.identity != nil && link.sources.count == 48 }
        if !up {
            Diag.log("noOSC[\(copy)] NEVER UP began \(began) now \(Diag.t) ports=\(wing.port)/\(wing.oscPort) status=\(link.status) queries=\(Diag.summary(wing.queries)) fds=\(Diag.fds())")
            let probe = WingDriver(endpoint: MixerEndpoint(host: "127.0.0.1", port: wing.port), oscPort: oscPort, timeout: .seconds(5))
            let identity = try? await probe.identify()
            Diag.log("noOSC[\(copy)] fresh probe: identity=\(String(describing: identity)) queries=\(Diag.summary(wing.queries))")
            try? await Task.sleep(for: .seconds(3))
            Diag.log("noOSC[\(copy)] 3 s later: status=\(link.status) queries=\(Diag.summary(wing.queries))")
        }
        #expect(up)
    }

    @Test("X-Air power cycle (#1215)", arguments: 0..<25)
    func powerCycle(_ copy: Int) async throws {
        var state = FakeXAirMixer.State()
        state.channels[0] = .init(name: "Kick", color: 1)
        state.usbRouting = XAirDriverTests.defaultRouting
        let mixer = try await FakeXAirMixer(state)
        let link = MixerLinkController(timeout: Loopback.mixedTimeout, renewEvery: .milliseconds(100))
        let began = Diag.t
        await link.connect(to: "127.0.0.1:\(mixer.port)", usbChannelCount: 18)
        let connected = link.sources[safe: 0]?.name == "Kick"
        if !connected {
            Diag.log("power[\(copy)] CONNECT FAILED began \(began) now \(Diag.t) port=\(mixer.port) status=\(link.status) queries=\(mixer.queries.count) last=\(mixer.queries.suffix(3))")
        }

        mixer.powerOff()
        let down = await eventually(30) { if case .down = link.status { true } else { false } }
        mixer.update { $0.channels[0].name = "Bass Drum" }
        let onStart = ContinuousClock.now
        let on = await withTaskGroup(of: Bool.self) { group in
            group.addTask { (try? await mixer.powerOn()) != nil }
            group.addTask { try? await Task.sleep(for: .seconds(30)); return false }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        if !on || !connected || !down {
            Diag.log("power[\(copy)] \(Diag.t) connected=\(connected) down=\(down) powerOn=\(on) after \(ContinuousClock.now - onStart) status=\(link.status)")
        }
        let back = await eventually(30) { link.sources[safe: 0]?.name == "Bass Drum" }
        mixer.rename(channel: 2, to: "Snare")
        let pushed = await eventually(30) { link.sources[safe: 1]?.name == "Snare" }
        if !back || !pushed {
            Diag.log("power[\(copy)] \(Diag.t) back=\(back) pushed=\(pushed) status=\(link.status) sources=\(link.sources.prefix(2).map(\.name)) queries=\(mixer.queries.count) last=\(mixer.queries.suffix(4)) fds=\(Diag.fds())")
        }
        #expect(connected && down && on && back && pushed)
    }
}
