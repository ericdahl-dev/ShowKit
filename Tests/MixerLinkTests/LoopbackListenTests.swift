#if canImport(Network)
import Foundation
import Network
import Testing

/// The listener every fake Mixer stands on.
@Suite("Loopback listener")
struct LoopbackListenTests {
    /// macOS can hand a new fake Mixer a port that a client used a moment ago. Nothing then gets through to it: the
    /// Mixer answered its knock on one port and never heard a query on the other, and the Link stayed down for as long
    /// as the test waited (ShowRecorder #1248).
    @Test("A listener asked onto a port that a client just used moves to a port that can be reached")
    func movesOffAnUnreachablePort() async throws {
        let (other, otherPort) = try await Loopback.listen { Self.echo($0) }
        defer { other.cancel() }
        // After this exchange every new connection to `used` gets `otherPort` as its local port, which is taken.
        let used = try #require(await Self.ask(otherPort))

        let (listener, port) = try await Loopback.listen(on: NWEndpoint.Port(rawValue: used)!) { Self.echo($0) }
        defer { listener.cancel() }

        #expect(await Self.ask(port) != nil)
        #expect(await Self.ask(port) != nil)
    }

    /// Answers every datagram with itself.
    private static func echo(_ connection: NWConnection) {
        connection.receiveMessage { data, _, _, error in
            guard error == nil, let data else { return }
            connection.send(content: data, completion: .contentProcessed { _ in })
            echo(connection)
        }
    }

    /// Sends one datagram to `port` from a new connection. Returns the local port that connection used once the
    /// answer is back, or nil when the connection can't get through.
    private static func ask(_ port: UInt16) async -> UInt16? {
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .udp)
        defer { connection.cancel() }
        let answers = AsyncStream<Bool>.makeStream()
        connection.stateUpdateHandler = { state in
            switch state {
            case .waiting, .failed: answers.continuation.yield(false)
            default: break
            }
        }
        connection.start(queue: .global())
        connection.receiveMessage { data, _, _, _ in answers.continuation.yield(data != nil) }
        connection.send(content: Data("ping".utf8), completion: .contentProcessed { _ in })
        let giveUp = Task {
            try await Task.sleep(for: Loopback.replyTimeout)
            answers.continuation.yield(false)
        }
        defer { giveUp.cancel() }
        var iterator = answers.stream.makeAsyncIterator()
        guard await iterator.next() == true else { return nil }
        guard case .hostPort(_, let local)? = connection.currentPath?.localEndpoint else { return nil }
        return local.rawValue
    }
}
#endif
