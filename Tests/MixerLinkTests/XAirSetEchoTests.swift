#if canImport(Network)
import Foundation
@testable import MixerLink
import OSC
import Synchronization
import Testing

/// What a real XR18 (firmware 1.26) sends back after a set: nothing to a sender that hasn't subscribed; to one that has
/// sent /xremote, the set about 3 ms later as a normal message with its value, at the address set (the leaf, such as
/// `/routing/usb/05/pos`). No message without arguments was seen either way. The fake mixer does the same.
@Suite("X Air set echo")
struct XAirSetEchoTests {
    static func state() -> FakeXAirMixer.State {
        var state = FakeXAirMixer.State()
        state.usbRouting = (0..<18).map { [Int32($0), 0] }
        state.echoesSets = true
        return state
    }

    func client(for mixer: FakeXAirMixer) throws -> OSCUDPClient {
        OSCUDPClient(endpoint: try #require(MixerEndpoint(parsing: "127.0.0.1:\(mixer.port)")))
    }

    /// Collects every message the client didn't ask for.
    final class Unsolicited: Sendable {
        /// In a class of its own, so the collecting task can share it (a `Mutex` can't be captured).
        private final class Box: Sendable {
            let messages = Mutex<[OSCMessage]>([])
        }

        private let box = Box()
        private let task: Task<Void, Never>

        init(_ client: OSCUDPClient) {
            let box = self.box
            task = Task { for await message in client.unsolicited { box.messages.withLock { $0.append(message) } } }
        }

        deinit { task.cancel() }

        var all: [OSCMessage] { box.messages.withLock { $0 } }

        /// Waits until at least one message came, at most `timeout`.
        func first(within timeout: Duration = .seconds(2)) async -> [OSCMessage] {
            let deadline = ContinuousClock.now + timeout
            while all.isEmpty, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
            return all
        }
    }

    @Test("A sender that hasn't subscribed gets nothing back for a set")
    func unsubscribedGetsNothing() async throws {
        let mixer = try await FakeXAirMixer(Self.state())
        let client = try client(for: mixer)
        let unsolicited = Unsolicited(client)

        await client.send(OSCMessage("/routing/usb/01/pos", [.int(8)]))
        // The fake answers in order, so once /xinfo is back the set has been taken.
        _ = try await client.request(OSCMessage("/xinfo"), timeout: Loopback.replyTimeout)
        try await Task.sleep(for: .milliseconds(200))

        #expect(mixer.writes.map(\.address) == ["/routing/usb/01/pos"])
        #expect(unsolicited.all == [])
    }

    @Test("A sender subscribed with /xremote gets the set back with its value, at the address set")
    func subscribedGetsTheValue() async throws {
        let mixer = try await FakeXAirMixer(Self.state())
        let client = try client(for: mixer)
        let unsolicited = Unsolicited(client)

        await client.send(OSCMessage("/xremote"))
        _ = try await client.request(OSCMessage("/xinfo"), timeout: Loopback.replyTimeout)
        await client.send(OSCMessage("/routing/usb/01/pos", [.int(8)]))

        #expect(await unsolicited.first() == [OSCMessage("/routing/usb/01/pos", [.int(8)])])
    }

    @Test("A pushed /routing/usb/NN/pos never answers a pending read of /routing/usb/NN")
    func pushedLeafNeverAnswersTheRead() async throws {
        var state = Self.state()
        state.silentAddresses = ["/routing/usb/01"]
        let mixer = try await FakeXAirMixer(state)
        let client = try client(for: mixer)
        let unsolicited = Unsolicited(client)
        await client.send(OSCMessage("/xremote"))
        _ = try await client.request(OSCMessage("/xinfo"), timeout: Loopback.replyTimeout)

        let read = Task { try await client.request(OSCMessage("/routing/usb/01"), timeout: .seconds(1)) }
        try await Task.sleep(for: .milliseconds(50))
        await client.send(OSCMessage("/routing/usb/01/pos", [.int(8)]))

        await #expect(throws: MixerLinkProblem.self) { try await read.value }
        #expect(unsolicited.all.contains(OSCMessage("/routing/usb/01/pos", [.int(8)])), "the push reached the client")
    }

    @Test("An argument-free echo (not seen on a real XR18) is never read as a reply either")
    func argumentFreeEchoIsIgnored() async throws {
        var state = Self.state()
        state.echoesSets = false
        state.echoesSetsWithoutArguments = true
        let mixer = try await FakeXAirMixer(state)
        let client = try client(for: mixer)

        await client.send(OSCMessage("/ch/02/config/name", [.string("Snare")]))
        let reply = try await client.request(OSCMessage("/ch/02/config/name"), timeout: Loopback.replyTimeout)

        #expect(reply == OSCMessage("/ch/02/config/name", [.string("Snare")]))
    }
}
#endif
