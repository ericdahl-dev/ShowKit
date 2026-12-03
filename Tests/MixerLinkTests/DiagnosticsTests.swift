#if canImport(Network)
import Foundation
import MixerLink
import Network
import Testing

// DIAGNOSTICS ONLY (ShowRecorder #1248): never merge. Which fake WINGs stop hearing a new driver while many client
// connections are open, and what is special about them.

enum Diag {
    static func log(_ text: String) {
        fputs("[diag] \(text)\n", stderr)
    }

    static func localPort(_ connection: NWConnection) -> UInt16? {
        if case .hostPort(_, let port)? = connection.currentPath?.localEndpoint { return port.rawValue }
        return nil
    }
}

@Suite("Diagnostics: census 2")
struct Census2Tests {
    @Test("Every fake WING is asked by a new driver while idle clients stay open", arguments: [20, 0])
    func census(idle: Int) async throws {
        var wings: [FakeWing] = []
        for _ in 0..<150 { wings.append(try await FakeWing(WingLiveUpdatesTests.twoChannelWing())) }
        var listenerPorts: [UInt16: String] = [:]
        for (index, wing) in wings.enumerated() {
            listenerPorts[wing.port] = "knock\(index)"
            listenerPorts[wing.oscPort] = "osc\(index)"
        }
        var clients: [(connection: NWConnection, wing: Int)] = []
        for index in 0..<(idle * wings.count) {
            let wing = index % wings.count
            let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: wings[wing].oscPort)!, using: .udp)
            connection.start(queue: .global(qos: .userInitiated))
            clients.append((connection, wing))
        }
        try await Task.sleep(for: .seconds(5))

        var byPort: [UInt16: [Int]] = [:]   // local port -> indexes into clients
        var states: [String: Int] = [:]
        for (index, client) in clients.enumerated() {
            states["\(client.connection.state)", default: 0] += 1
            if let port = Diag.localPort(client.connection) { byPort[port, default: []].append(index) }
        }
        Diag.log("census2[idle=\(idle)] clients=\(clients.count) states=\(states) distinctLocalPorts=\(byPort.count)")
        var special: Set<Int> = []
        for (port, indexes) in byPort where indexes.count > 1 || listenerPorts[port] != nil {
            let targets = Set(indexes.map { clients[$0].wing })
            special.formUnion(targets)
            let detail = indexes.prefix(4).map { "\(clients[$0].connection.state) path=\(String(describing: clients[$0].connection.currentPath?.status)) local=\(String(describing: clients[$0].connection.currentPath?.localEndpoint)) remote=\(String(describing: clients[$0].connection.currentPath?.remoteEndpoint))" }
            Diag.log("census2[idle=\(idle)] local port \(port) used by \(indexes.count) clients to WINGs \(targets.sorted()) (their OSC ports \(targets.sorted().map { wings[$0].oscPort })); also a listener: \(listenerPorts[port] ?? "no"); \(detail)")
        }

        var deaf: [Int] = []
        for (index, wing) in wings.enumerated() {
            let driver = WingDriver(endpoint: MixerEndpoint(host: "127.0.0.1", port: wing.port), oscPort: wing.oscPort, timeout: .seconds(3))
            let knock = (try? await driver.identify()) != nil
            let heardBefore = wing.queries.filter { $0 == "/io/out/USB/1/grp" }.count
            let name = (try? await driver.sources(usbChannelCount: 1))?.first?.name
            guard !knock || name != "Kick" else { continue }
            deaf.append(index)
            let heard = wing.queries.filter { $0 == "/io/out/USB/1/grp" }.count - heardBefore
            let again = (try? await driver.sources(usbChannelCount: 1))?.first?.name
            let other = WingDriver(endpoint: MixerEndpoint(host: "127.0.0.1", port: wing.port), oscPort: wing.oscPort, timeout: .seconds(3))
            let fresh = (try? await other.sources(usbChannelCount: 1))?.first?.name
            let flows = DiagFlows.all.withLock { Array(($0[wing.oscPort] ?? []).suffix(10)) }
            Diag.log("census2[idle=\(idle)] DEAF wing=\(index) ports=\(wing.port)/\(wing.oscPort) special=\(special.contains(index)) knock=\(knock) name=\(name ?? "nil") heardByFake=\(heard) sameDriverAgain=\(again ?? "nil") newDriver=\(fresh ?? "nil") flows=\(flows)")
        }
        Diag.log("census2[idle=\(idle)] deaf=\(deaf) special=\(special.sorted())")
        for client in clients { client.connection.cancel() }
    }
}
#endif
