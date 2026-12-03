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

@Suite("Diagnostics: port census")
struct PortCensusTests {
    @Test("Listener ports against client local ports")
    func census() async throws {
        var wings: [FakeWing] = []
        for _ in 0..<150 { wings.append(try await FakeWing(WingLiveUpdatesTests.twoChannelWing())) }
        var listenerPorts: [UInt16: Int] = [:]   // port -> index of its WING
        for (index, wing) in wings.enumerated() {
            listenerPorts[wing.port] = index
            listenerPorts[wing.oscPort] = index
        }
        Diag.log("census: \(wings.count) WINGs, \(listenerPorts.count) distinct listener ports, range \(listenerPorts.keys.min() ?? 0)...\(listenerPorts.keys.max() ?? 0)")

        // Clients as OSCUDPClient makes them, each to some WING's OSC port, kept open.
        var clients: [(connection: NWConnection, wing: Int)] = []
        for index in 0..<3000 {
            let wing = index % wings.count
            let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: wings[wing].oscPort)!, using: .udp)
            connection.start(queue: .global(qos: .userInitiated))
            clients.append((connection, wing))
        }
        try await Task.sleep(for: .seconds(5))
        var clientPorts: [UInt16: Int] = [:]
        var unknown = 0, onAListener = 0, onItsOwnWing = 0, onItsOwnDestination = 0
        var hit: Set<Int> = []
        for client in clients {
            guard let port = Diag.localPort(client.connection) else { unknown += 1; continue }
            clientPorts[port, default: 0] += 1
            if let wing = listenerPorts[port] {
                onAListener += 1
                hit.insert(wing)
                if wing == client.wing { onItsOwnWing += 1 }
                if port == wings[client.wing].oscPort { onItsOwnDestination += 1 }
            }
        }
        let shared = clientPorts.values.filter { $0 > 1 }.count
        Diag.log("census: clients=\(clients.count) noLocalPort=\(unknown) distinctClientPorts=\(clientPorts.count) portsSharedByClients=\(shared) clientsOnAListenerPort=\(onAListener) onItsOwnWing=\(onItsOwnWing) onItsOwnDestination=\(onItsOwnDestination) range \(clientPorts.keys.min() ?? 0)...\(clientPorts.keys.max() ?? 0)")

        // Does a WING whose port a client also has still hear a new client? Against WINGs no client landed on.
        func heard(_ indexes: [Int]) async -> (knocks: Int, osc: Int, of: Int) {
            var knocks = 0, osc = 0
            for index in indexes {
                let wing = wings[index]
                let driver = WingDriver(endpoint: MixerEndpoint(host: "127.0.0.1", port: wing.port), oscPort: wing.oscPort, timeout: .seconds(3))
                if (try? await driver.identify()) != nil { knocks += 1 }
                if let sources = try? await driver.sources(usbChannelCount: 1), sources.first?.name == "Kick" { osc += 1 }
            }
            return (knocks, osc, indexes.count)
        }
        let hitList = Array(hit.sorted().prefix(40))
        let clear = Array((0..<wings.count).filter { !hit.contains($0) }.prefix(40))
        let heardHit = await heard(hitList)
        Diag.log("census: WINGs sharing a port with a client: \(hit.count); heard \(heardHit)")
        let heardClear = await heard(clear)
        Diag.log("census: WINGs sharing none: \(wings.count - hit.count); heard \(heardClear)")
        for client in clients { client.connection.cancel() }
    }
}
