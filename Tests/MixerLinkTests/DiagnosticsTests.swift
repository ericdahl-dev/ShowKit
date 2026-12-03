#if canImport(Network)
import Foundation
import MixerLink
import Network
import Synchronization
import Testing

// DIAGNOSTICS ONLY (ShowRecorder #1248): never merge. Does a flow that a listener never closed make a later listener
// on that flow's remote port unreachable?

enum Diag {
    static func log(_ text: String) {
        fputs("[diag] \(text)\n", stderr)
    }
}

/// A loopback UDP listener that answers every datagram and, like the fakes, keeps the flows it accepted.
final class DiagEcho: Sendable {
    let listener: NWListener
    let port: UInt16
    let flows: Mutex<[NWConnection]>
    let heard: Mutex<Int>

    init(listener: NWListener, port: UInt16, flows: Mutex<[NWConnection]>, heard: Mutex<Int>) {
        self.listener = listener
        self.port = port
        self.flows = flows
        self.heard = heard
    }

    static func listen(on port: NWEndpoint.Port = .any) async throws -> (echo: DiagEcho, tries: Int) {
        for attempt in 1...200 {
            let parameters = NWParameters.udp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
            let listener = try NWListener(using: parameters)
            let flows = Mutex<[NWConnection]>([])
            let heard = Mutex(0)
            let started = AsyncStream<UInt16?>.makeStream()
            listener.stateUpdateHandler = { [listener] update in
                switch update {
                case .ready: started.continuation.yield(listener.port?.rawValue)
                case .failed, .waiting: started.continuation.yield(nil)
                default: break
                }
            }
            listener.newConnectionHandler = { connection in
                flows.withLock { $0.append(connection) }
                connection.start(queue: .global())
                @Sendable func serve() {
                    connection.receiveMessage { data, _, _, error in
                        guard error == nil, let data else { return }
                        heard.withLock { $0 += 1 }
                        connection.send(content: data, completion: .contentProcessed { _ in })
                        serve()
                    }
                }
                serve()
            }
            listener.start(queue: .global())
            var iterator = started.stream.makeAsyncIterator()
            if let found = await iterator.next(), let found {
                return (DiagEcho(listener: listener, port: found, flows: flows, heard: heard), attempt)
            }
            listener.cancel()
            try await Task.sleep(for: .milliseconds(25))
        }
        throw CancellationError()
    }

    func closeFlows() {
        flows.withLock { for flow in $0 { flow.cancel() }; $0 = [] }
    }

    /// Sends one datagram to `port` from a new connection and reports what became of it.
    static func ask(_ port: UInt16) async throws -> (state: String, local: UInt16, replied: Bool) {
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .udp)
        let replied = Mutex(false)
        connection.start(queue: .global())
        connection.receiveMessage { data, _, _, _ in
            if data != nil { replied.withLock { $0 = true } }
        }
        connection.send(content: Data("ping".utf8), completion: .contentProcessed { _ in })
        try await Task.sleep(for: .milliseconds(600))
        var local: UInt16 = 0
        if case .hostPort(_, let found)? = connection.currentPath?.localEndpoint { local = found.rawValue }
        let state = "\(connection.state)"
        connection.cancel()
        return (state, local, replied.withLock { $0 })
    }
}

@Suite("Diagnostics: leaked flow")
struct LeakedFlowTests {
    @Test("A listener on a port that an unclosed flow elsewhere still names as its remote", arguments: 0..<12)
    func leakedFlow(_ copy: Int) async throws {
        let leaks = copy % 2 == 0
        let (first, _) = try await DiagEcho.listen()
        let before = try await DiagEcho.ask(first.port)   // its client is closed; `first` keeps the flow, as the fakes do
        if !leaks {
            first.closeFlows()
            try await Task.sleep(for: .milliseconds(300))
        }
        // A later fake is given the port that client used.
        let (second, tries) = try await DiagEcho.listen(on: NWEndpoint.Port(rawValue: before.local)!)
        let during = try await DiagEcho.ask(second.port)
        let heardDuring = second.heard.withLock { $0 }
        first.closeFlows()
        try await Task.sleep(for: .milliseconds(300))
        let after = try await DiagEcho.ask(second.port)
        Diag.log("leakedFlow[\(copy)] leaks=\(leaks) first=\(first.port) second=\(second.port) listenTries=\(tries) before=\(before) during=\(during) heardDuring=\(heardDuring) afterClosingFlows=\(after) heardAfter=\(second.heard.withLock { $0 })")
        first.listener.cancel()
        second.listener.cancel()
        second.closeFlows()
    }
}
#endif
