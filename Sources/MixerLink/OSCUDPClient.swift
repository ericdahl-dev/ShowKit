#if canImport(Network)
import Foundation
import Network
import OSC

/// Sends OSC queries over UDP and matches replies to them by address.
actor OSCUDPClient {
    private struct Pending {
        let id: UUID
        let address: String
        let continuation: CheckedContinuation<OSCMessage, any Error>
    }

    private let endpoint: MixerEndpoint
    private var connection: NWConnection
    private var started = false
    /// Set when the connection failed for good or stopped receiving. The next send or request opens a new one, so
    /// the Link can come back by itself after a Mixer power cycle or a network change (#321). The renewal loop sends
    /// every few seconds, which paces the rebuilds.
    private var needsRebuild = false
    /// Which connection a state change or receive error came from; one from a replaced connection is ignored.
    private var generation = 0
    private var pending: [Pending] = []
    /// Set when the connection reports a problem; pending and new requests fail with it.
    private var problem: MixerLinkProblem?
    /// Messages nobody asked for, such as the changes a Mixer pushes after /xremote.
    nonisolated let unsolicited: AsyncStream<OSCMessage>
    private let unsolicitedContinuation: AsyncStream<OSCMessage>.Continuation
    /// Every received packet, in arrival order. One task hands them on, so two pushes in a row are never swapped (a
    /// task per packet could run them in either order, and two quick renames could end on the older name).
    private nonisolated let received: AsyncStream<[OSCMessage]>.Continuation

    /// Changes whenever another Mixer could have taken this one's place unnoticed: the connection had a problem, or
    /// nothing arrived for longer than `silenceLimit` (#89). A single unanswered request doesn't change it.
    private(set) var session = UUID()
    /// Over the 6.5 s a healthy Link can go without a message: renewals run every 5 s with a 1.5 s timeout.
    private let silenceLimit: Duration
    /// When the last message arrived. `ContinuousClock` keeps counting while the app is suspended.
    private var lastReceived: ContinuousClock.Instant?

    init(endpoint: MixerEndpoint, silenceLimit: Duration = .seconds(8)) {
        self.endpoint = endpoint
        self.silenceLimit = silenceLimit
        (unsolicited, unsolicitedContinuation) = AsyncStream.makeStream()
        connection = Self.makeConnection(to: endpoint)
        let (packets, received) = AsyncStream<[OSCMessage]>.makeStream()
        self.received = received
        Task { [weak self] in
            for await messages in packets { await self?.deliver(messages) }
        }
    }

    /// On the network the Mixer was found on, when the endpoint names one the system lists (#92); a rebuild looks it up
    /// again, so a USB Ethernet adapter plugged back in is used again.
    private static func makeConnection(to endpoint: MixerEndpoint) -> NWConnection {
        NWConnection(host: NWEndpoint.Host(endpoint.host), port: NWEndpoint.Port(rawValue: endpoint.port) ?? 10024,
                     using: endpoint.udpParameters())
    }

    deinit {
        received.finish()
        unsolicitedContinuation.finish()
        connection.cancel()
    }

    /// Sends `message` without waiting for a reply.
    func send(_ message: OSCMessage) {
        startIfNeeded()
        connection.send(content: Data(message.encoded()), completion: .contentProcessed { _ in })
    }

    /// Sends all of `messages`, or none and returns false when `session` is no longer `inSession`. Nothing here awaits, so
    /// the session can't change partway (#89).
    func send(_ messages: [OSCMessage], inSession: UUID) -> Bool {
        guard inSession == session else { return false }
        for message in messages { send(message) }
        return true
    }

    /// Sends `message` and waits for the first reply with `replyAddress` (by default the same address).
    func request(_ message: OSCMessage, replyAddress: String? = nil, timeout: Duration) async throws(MixerLinkProblem) -> OSCMessage {
        startIfNeeded()
        if let problem { throw problem }
        let id = UUID()
        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    pending.append(Pending(id: id, address: replyAddress ?? message.address, continuation: continuation))
                    let connection = connection
                    connection.send(content: Data(message.encoded()), completion: .contentProcessed { [weak self] error in
                        guard let error, let self else { return }
                        // With the path, a send refused for Local Network access says so, not "join the Wi-Fi".
                        let problem = MixerLinkProblem(error, path: connection.currentPath, host: self.endpoint.host, port: self.endpoint.port)
                        Task { await self.fail(id, with: problem) }
                    })
                    Task { [weak self] in
                        try? await Task.sleep(for: timeout)
                        await self?.fail(id, with: .noReply(host: self?.endpoint.host ?? ""))
                    }
                }
            } onCancel: {
                // A probe that lost the detection race is canceled: it stops waiting now, not at its timeout (#890).
                // The hop runs on the actor after the request is pending, since nothing suspends before that.
                Task { await self.fail(id, with: .noReply(host: self.endpoint.host)) }
            }
        } catch let problem as MixerLinkProblem {
            throw problem
        } catch {
            throw .other(String(describing: error))
        }
    }

    private func startIfNeeded() {
        if needsRebuild { rebuild() }
        guard !started else { return }
        started = true
        let connection = connection, generation = generation
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .waiting(let error):
                // Waiting recovers by itself (the network comes back); fail requests meanwhile.
                let problem = MixerLinkProblem(error, path: connection.currentPath, host: self.endpoint.host, port: self.endpoint.port)
                Task { await self.connectionWaiting(problem, generation: generation) }
            case .failed(let error):
                Task { await self.connectionFailed(error, path: connection.currentPath, generation: generation) }
            case .ready:
                Task { await self.connectionReady(generation: generation) }
            default:
                break
            }
        }
        connection.start(queue: .global(qos: .userInitiated))
        receive(on: connection, generation: generation)
    }

    private nonisolated func receive(on connection: NWConnection, generation: Int) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, let packet = try? OSCPacket(decoding: Array(data)) {
                self.received.yield(packet.messages)
            }
            if error == nil {
                self.receive(on: connection, generation: generation)
            } else {
                Task { await self.receiveFailed(generation: generation) }
            }
        }
    }

    /// The device's own IPv4 address on the connection in use, such as "192.168.1.23": it tells which network the
    /// connection really went out on, held to one or not (#118). Nil unless the connection is ready.
    var localAddress: String? {
        guard !needsRebuild, connection.state == .ready,
              case .hostPort(.ipv4(let address), _)? = connection.currentPath?.localEndpoint else { return nil }
        return address.rawValue.map { "\($0)" }.joined(separator: ".")
    }

    /// The network the connection in use went out on, as Find Mixers labels it (#118).
    func linkNetwork() async -> NetworkInterface? {
        guard let localAddress else { return nil }
        return await ScanPlan.network(at: localAddress)
    }

    /// Replaces the connection with a new one to the same Mixer.
    private func rebuild() {
        connection.stateUpdateHandler = nil
        connection.cancel()
        connection = Self.makeConnection(to: endpoint)
        generation += 1
        started = false
        needsRebuild = false
        problem = nil
    }

    private func deliver(_ messages: [OSCMessage]) {
        // Before any reply is handed on, so whoever asked sees the new session.
        let now = ContinuousClock.now
        if let lastReceived, now - lastReceived > silenceLimit { session = UUID() }
        lastReceived = now
        for message in messages {
            // Replies match by exact address. A real XR18 (firmware 1.26) pushes a set back only to a subscribed
            // sender, as a normal message with its value at the address set; it was never seen to send a message
            // without arguments. One without arguments is still never the reply to a query.
            guard !message.arguments.isEmpty, let index = pending.firstIndex(where: { $0.address == message.address }) else {
                unsolicitedContinuation.yield(message)
                continue
            }
            pending.remove(at: index).continuation.resume(returning: message)
        }
    }

    private func fail(_ id: UUID, with problem: MixerLinkProblem) {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        pending.remove(at: index).continuation.resume(throwing: problem)
    }

    /// The network came back: stop failing requests with the problem it had.
    private func connectionReady(generation: Int) {
        guard generation == self.generation else { return }
        problem = nil
    }

    private func connectionWaiting(_ problem: MixerLinkProblem, generation: Int) {
        guard generation == self.generation else { return }
        failPending(with: problem)
    }

    /// The connection failed for good. Pending requests fail with the problem; the next one opens a new connection.
    func connectionFailed(_ error: NWError, path: NWPath? = nil, generation: Int? = nil) {
        guard generation ?? self.generation == self.generation else { return }
        failPending(with: MixerLinkProblem(error, path: path, host: endpoint.host, port: endpoint.port))
        needsRebuild = true
    }

    /// The connection stopped receiving. Nothing more would arrive on it, so the next request opens a new one, and the
    /// requests waiting on it fail now as no reply, as their timeouts would have, instead of holding the Link up to a
    /// timeout longer before it goes down and is tried again (ShowRecorder #890).
    func receiveFailed(generation: Int? = nil) {
        guard generation ?? self.generation == self.generation else { return }
        connection.stateUpdateHandler = nil
        connection.cancel()
        needsRebuild = true
        // The problem it sets lasts only until the next request, which rebuilds first.
        failPending(with: .noReply(host: endpoint.host))
    }

    private func failPending(with problem: MixerLinkProblem) {
        self.problem = problem
        session = UUID()
        let failed = pending
        pending.removeAll()
        for request in failed { request.continuation.resume(throwing: problem) }
    }
}

extension MixerLinkProblem {
    /// Maps a Network.framework error (and the path, when known) to something an operator can act on.
    init(_ error: NWError, path: NWPath?, host: String, port: UInt16) {
        if path?.unsatisfiedReason == .localNetworkDenied {
            self = .localNetworkDenied
            return
        }
        switch error {
        case .posix(.ENETUNREACH), .posix(.EHOSTUNREACH), .posix(.ENETDOWN), .posix(.EHOSTDOWN):
            self = .networkUnreachable
        case .posix(.ECONNREFUSED),  // the host is there but nothing listens on the port
             .posix(.ETIMEDOUT), .posix(.ECONNRESET):
            self = .noReply(host: host)
        case .posix(.EADDRNOTAVAIL):  // this device's address went away: the Wi-Fi changed or dropped
            self = .networkUnreachable
        case .dns(-65570):  // kDNSServiceErr_PolicyDenied: local network access refused
            self = .localNetworkDenied
        case .dns(-65554), .dns(-65538), .dns(-65568):  // no such record, no such name, timed out
            self = .hostNotFound(host)
        default:
            self = .cantConnect(host: host, port: port, code: Int(error.errorCode))
        }
    }
}
#endif
