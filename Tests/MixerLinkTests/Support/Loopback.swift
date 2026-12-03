/// Timing for tests that talk to a fake Mixer over loopback UDP (#462). The fake always answers, so a generous reply
/// timeout costs nothing when the Mac is idle and stops a busy Mac (several sessions building at once) from turning a
/// slow answer into `.noReply`. Production keeps its own 1–1.5 s; tests that wait on silence keep short ones.
enum Loopback {
    static let replyTimeout: Duration = .seconds(10)
    /// For a test that also waits on silence (a silent port, a scan that listens until its timeout): long enough for a
    /// busy Mac's answer, short enough that the silence costs little.
    static let mixedTimeout: Duration = .seconds(3)
}

#if canImport(Network)
import Foundation
import Network

extension Loopback {
    /// Opens a loopback UDP listener on `requested` and hands every connection it accepts, already started, to `serve`.
    /// Returns the listener with its port.
    ///
    /// A listen that fails is tried again: right after a fake Mixer's power-off, with a Link still asking, its port is
    /// often still taken (EADDRINUSE) for a moment, and waiting for a `.ready` that never came hung the whole test run
    /// (ShowRecorder #1215).
    ///
    /// A listener that nothing can reach moves to another port, unless `keepsPort`. macOS can hand a new listener a
    /// port that a client used a moment ago to talk to another listener in this process. Every new connection to such
    /// a port then waits on EADDRINUSE, for as long as was measured, so a fake Mixer there never hears its driver
    /// (ShowRecorder #1248).
    static func listen(
        on requested: NWEndpoint.Port = .any, keepsPort: Bool = false, reusesPort: Bool = false,
        serve: @escaping @Sendable (NWConnection) -> Void
    ) async throws -> (NWListener, UInt16) {
        var port = requested
        var failure: NWError?
        for _ in 0..<listenTries {
            let parameters = NWParameters.udp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
            parameters.allowLocalEndpointReuse = reusesPort
            let listener = try NWListener(using: parameters)
            let started = AsyncStream<Result<UInt16, NWError>>.makeStream()
            listener.stateUpdateHandler = { [listener] update in
                switch update {
                case .ready: if let port = listener.port?.rawValue { started.continuation.yield(.success(port)) }
                case .failed(let error), .waiting(let error): started.continuation.yield(.failure(error))
                default: break
                }
            }
            listener.newConnectionHandler = { connection in
                connection.start(queue: .global())
                serve(connection)
            }
            listener.start(queue: .global())
            var iterator = started.stream.makeAsyncIterator()
            switch await iterator.next() {
            case .success(let found)?:
                if keepsPort || !keepsPort { return (listener, found) }   // DIAGNOSTICS: check off
                if await isReachable(found) { return (listener, found) }
                port = .any
            case .failure(let error)?: failure = error
            case nil: break   // the test was canceled
            }
            listener.cancel()
            try await Task.sleep(for: .milliseconds(25))
        }
        throw failure ?? NWError.posix(.ETIMEDOUT)
    }

    /// How many times a listen is tried, 25 ms apart: 10 s in all. One more try was enough in every run seen.
    private static let listenTries = 400

    /// Whether two new connections at once get through to the loopback UDP `port`. Nothing is sent, so the listener
    /// there sees neither. On a port that can't be reached, macOS gives every connection the same local port: the
    /// first waits on EADDRINUSE while that port is taken, and the second does when the first holds it.
    static func isReachable(_ port: UInt16) async -> Bool {
        let connections = (0..<2).map { _ in
            NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .udp)
        }
        defer { for connection in connections { connection.cancel() } }
        for connection in connections {
            let states = AsyncStream<Bool>.makeStream()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: states.continuation.yield(true)
                case .waiting, .failed, .cancelled: states.continuation.yield(false)
                default: break
                }
            }
            connection.start(queue: .global())
            var iterator = states.stream.makeAsyncIterator()
            guard await iterator.next() == true else { return false }
        }
        return true
    }
}
#endif
