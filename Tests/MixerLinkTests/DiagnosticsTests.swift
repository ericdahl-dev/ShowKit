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

@Suite("Diagnostics: fresh reads")
struct FreshReadsTests {
    /// `idle` clients stay connected to each WING's OSC port without sending, as in the census.
    @Test("A new driver reads one Source from a fake WING, many times", arguments: [0, 20])
    func freshReads(idle: Int) async throws {
        var wings: [FakeWing] = []
        for _ in 0..<40 { wings.append(try await FakeWing(WingLiveUpdatesTests.twoChannelWing())) }
        var clients: [NWConnection] = []
        for wing in wings {
            for _ in 0..<idle {
                let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: wing.oscPort)!, using: .udp)
                connection.start(queue: .global(qos: .userInitiated))
                clients.append(connection)
            }
        }
        try await Task.sleep(for: .seconds(2))
        var reads = 0, failed = 0
        func heard(_ wing: FakeWing) -> Int { wing.queries.filter { $0 == "/io/out/USB/1/grp" }.count }
        for round in 1...25 {
            for (index, wing) in wings.enumerated() {
                let driver = WingDriver(endpoint: MixerEndpoint(host: "127.0.0.1", port: wing.port), oscPort: wing.oscPort, timeout: .seconds(2))
                let before = heard(wing)
                reads += 1
                let first = (try? await driver.sources(usbChannelCount: 1))?.first?.name
                guard first != "Kick" else { continue }
                failed += 1
                let afterFirst = heard(wing)
                let again = (try? await driver.sources(usbChannelCount: 1))?.first?.name
                let afterAgain = heard(wing)
                let other = WingDriver(endpoint: MixerEndpoint(host: "127.0.0.1", port: wing.port), oscPort: wing.oscPort, timeout: .seconds(2))
                let fresh = (try? await other.sources(usbChannelCount: 1))?.first?.name
                let last = DiagFlows.all.withLock { Array(($0[wing.oscPort] ?? []).suffix(14)) }
                Diag.log("fresh[idle=\(idle)] FAILED round=\(round) wing=\(index) oscPort=\(wing.oscPort) heardFirst=\(afterFirst - before) sameDriverAgain=\(again ?? "nil") heardAgain=\(afterAgain - afterFirst) newDriver=\(fresh ?? "nil") flows=\(DiagFlows.count(wing.oscPort)) last=\(last)")
            }
        }
        Diag.log("fresh[idle=\(idle)] reads=\(reads) failed=\(failed)")
        for client in clients { client.cancel() }
    }
}
