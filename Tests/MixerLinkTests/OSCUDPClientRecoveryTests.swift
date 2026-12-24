#if canImport(Network)
import Foundation
@testable import MixerLink
import Network
import OSC
import Testing

/// The UDP client rebuilds its connection after it fails, so the Link can come back by itself (#321).
@Suite("OSC client recovery")
struct OSCUDPClientRecoveryTests {
    func client(for mixer: FakeXAirMixer) throws -> OSCUDPClient {
        OSCUDPClient(endpoint: try #require(MixerEndpoint(parsing: "127.0.0.1:\(mixer.port)")))
    }

    @Test("After the connection fails, the next request opens a new one and gets its reply")
    func rebuildsAfterFailure() async throws {
        let mixer = try await FakeXAirMixer()
        let client = try client(for: mixer)
        _ = try await client.request(OSCMessage("/xinfo", []), timeout: Loopback.replyTimeout)

        await client.connectionFailed(.posix(.ECONNREFUSED))

        let reply = try await client.request(OSCMessage("/xinfo", []), timeout: Loopback.replyTimeout)
        #expect(reply.address == "/xinfo")
    }

    @Test("After a receive error, replies still arrive: receiving starts again on a new connection")
    func receivesAfterReceiveError() async throws {
        let mixer = try await FakeXAirMixer()
        let client = try client(for: mixer)
        _ = try await client.request(OSCMessage("/xinfo", []), timeout: Loopback.replyTimeout)

        await client.receiveFailed()

        let reply = try await client.request(OSCMessage("/xinfo", []), timeout: Loopback.replyTimeout)
        #expect(reply.address == "/xinfo")
    }

    @Test("A receive error fails the request waiting on that connection at once, not at its timeout (ShowRecorder #890)")
    func receiveErrorFailsPendingRequest() async throws {
        var silent = FakeXAirMixer.State()
        silent.answers = false
        let mixer = try await FakeXAirMixer(silent)
        let client = try client(for: mixer)
        let started = ContinuousClock.now
        let waiting = Task { () -> Result<OSCMessage, MixerLinkProblem> in
            do throws(MixerLinkProblem) {
                return .success(try await client.request(OSCMessage("/xinfo", []), timeout: .seconds(30)))
            } catch {
                return .failure(error)
            }
        }
        // The Mixer got the query: the request is pending and its send is done, so only the receive error can end it
        // before its timeout (#1013's test sent the error before that and passed without a fix).
        let deadline = ContinuousClock.now + .seconds(10)
        while !mixer.queries.contains("/xinfo"), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(mixer.queries.contains("/xinfo"))

        await client.receiveFailed()

        let result = await waiting.value
        #expect(ContinuousClock.now - started < .seconds(8), "the request ended on the receive error, not its 30 s timeout")
        #expect(result == .failure(.noReply(host: "127.0.0.1")))
    }

    @Test("A receive error changes the session, and a batch for the old one sends nothing (#89)")
    func receiveErrorChangesSession() async throws {
        let mixer = try await FakeXAirMixer()
        let client = try client(for: mixer)
        _ = try await client.request(OSCMessage("/xinfo"), timeout: Loopback.replyTimeout)
        let old = await client.session

        await client.receiveFailed()

        #expect(await client.session != old)
        #expect(await client.send([OSCMessage("/routing/usb/05/src", [.int(36)])], inSession: old) == false)
        // The fake answers in order, so once /xinfo is back any write has been taken.
        _ = try await client.request(OSCMessage("/xinfo"), timeout: Loopback.replyTimeout)
        #expect(mixer.writes.isEmpty)
    }
}
#endif
