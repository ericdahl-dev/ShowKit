#if canImport(Network)
import MixerLink
import OSC
import Testing

/// Naming a WING's USB Channels (#417): each USB output's routing (`/io/out/USB/n/grp` and `/in`) says which Source it
/// carries, and that Source's name and color (`/io/in/<grp>/<in>/name` and `/col`) name the USB Channel. Paths and
/// reply formats from the WING Remote Protocols document (Maillot, V3.0.5-1); checked against no real WING, and
/// wingemul answers no OSC.
@Suite("WING Sources")
struct WingSourcesTests {
    /// A WING with USB outputs patched as `routing` (USB n -> group, input) and Sources named and colored as `sources`.
    static func wing(routing: [Int: (String, Int)], sources: [String: (String, Int)] = [:]) -> FakeWing.State {
        var state = FakeWing.State()
        for (usb, (group, input)) in routing {
            state.replies["/io/out/USB/\(usb)/grp"] = [.string(group)]
            state.replies["/io/out/USB/\(usb)/in"] = FakeWing.intReply(input)
        }
        for usb in 1...48 where routing[usb] == nil {
            state.replies["/io/out/USB/\(usb)/grp"] = [.string("OFF")]
            state.replies["/io/out/USB/\(usb)/in"] = FakeWing.intReply(1)
        }
        for (path, (name, color)) in sources {
            state.replies["/io/in/\(path)/name"] = [.string(name)]
            state.replies["/io/in/\(path)/col"] = FakeWing.intReply(color)
        }
        return state
    }

    static func driver(_ wing: FakeWing, timeout: Duration = Loopback.replyTimeout) -> WingDriver {
        WingDriver(endpoint: MixerEndpoint(host: "127.0.0.1", port: wing.port), oscPort: wing.oscPort, timeout: timeout)
    }

    @Test("Each USB Channel is named and colored after the Source patched to it")
    func namesFromRouting() async throws {
        let wing = try await FakeWing(Self.wing(
            routing: [1: ("LCL", 1), 2: ("A", 5), 48: ("USB", 3)],
            sources: ["LCL/1": ("Kick", 9), "A/5": ("Lead Vox", 7), "USB/3": ("Click", 4)]))

        let sources = try await Self.driver(wing).sources(usbChannelCount: 48)

        #expect(sources.count == 48)
        #expect(sources[safe: 0]?.name == "Kick")
        #expect(sources[safe: 0]?.color == MixerColor(hue: .red, inverted: false))
        #expect(sources[safe: 0]?.routedFrom == "LCL:1")
        #expect(sources[safe: 1]?.name == "Lead Vox")
        #expect(sources[safe: 1]?.color == MixerColor(hue: .yellow, inverted: false))
        #expect(sources[safe: 47]?.name == "Click")
        #expect(sources[safe: 47]?.color == MixerColor(hue: .cyan, inverted: false))
    }

    @Test("A USB output patched to nothing, or to a bus, main or matrix, keeps its USB Channel name")
    func unpatchedOrMix() async throws {
        let wing = try await FakeWing(Self.wing(routing: [1: ("OFF", 1), 2: ("BUS", 3), 3: ("MAIN", 1)]))

        let sources = try await Self.driver(wing).sources(usbChannelCount: 3)

        #expect(sources.map(\.name) == ["USB 01", "USB 02", "USB 03"])
        #expect(sources.allSatisfy { !$0.hasMixerName && $0.routedFrom == nil })
    }

    @Test("A Source with no name keeps the USB Channel name but shows the Source's color")
    func unnamedSource() async throws {
        let wing = try await FakeWing(Self.wing(routing: [1: ("LCL", 2)], sources: ["LCL/2": ("", 5)]))

        let sources = try await Self.driver(wing).sources(usbChannelCount: 1)

        #expect(sources.first?.name == "USB 01")
        #expect(sources.first?.hasMixerName == false)
        #expect(sources.first?.color == MixerColor(hue: .green, inverted: false))
        #expect(sources.first?.routedFrom == "LCL:2")
    }

    @Test("A WING that answers no OSC (wingemul) names nothing, and costs one timeout, not one per USB Channel")
    func noOSC() async throws {
        let wing = try await FakeWing(.init(answersOSC: false))
        let clock = ContinuousClock()
        let start = clock.now

        let sources = try await Self.driver(wing, timeout: .milliseconds(300)).sources(usbChannelCount: 48)

        #expect(sources.map(\.name) == (1...48).map { Source.fallback(usbChannel: $0).name })
        #expect(clock.now - start < .seconds(5))
        // The fake logs a query when its receive loop gets to it, which on a loaded runner can be after the driver
        // has already given up; wait for the log (bounded), then check nothing more was sent.
        #expect(await eventually(5) { !wing.queries.isEmpty })
        #expect(wing.queries.count == 1, "it stops at the first unanswered query")
    }

    @Test("Now that it reads routing, a WING's 48 USB Channels are all nameable")
    func capabilities() async throws {
        let wing = try await FakeWing()
        let identity = MixerIdentity(networkName: "", model: "ngc-full", firmware: "")
        #expect(Self.driver(wing).capabilities(for: identity) == MixerCapabilities(usbChannelCount: 48, nameableUSBChannelCount: 48))
    }

    @Test("WING colors 1 to 12 map to the nearest of the eight hues (palette names not confirmed from a WING)",
          arguments: [(1, MixerColor.Hue.blue), (2, .blue), (3, .blue), (4, .cyan), (5, .green), (6, .green), (7, .yellow),
                      (8, .yellow), (9, .red), (10, .red), (11, .magenta), (12, .magenta), (0, .off), (13, .off)])
    func colors(index: Int, hue: MixerColor.Hue) {
        #expect(MixerColor(wingIndex: index) == MixerColor(hue: hue, inverted: false))
    }
}

/// A WING that answers the knock on 2222 but never answers OSC on 2223, as Maillot's wingemul does (Eric, 2026-11-10):
/// the Link must come up within a bounded wait with every USB Channel on its generic name, and stay up, so Takes record
/// with "USB 01" … "USB 48" Stems. No hang, no crash.
@MainActor
@Suite("WING that answers no OSC")
struct WingWithoutOSCTests {
    @Test("The Link comes up within a bounded wait, names every USB Channel generically, and stays up")
    func linkUpWithGenericNames() async throws {
        // The first knocks go unanswered, as on a starved CI runner (#1223): Connect's tries all miss, and the Link
        // comes up when it keeps trying (#1209).
        let wing = try await FakeWing(.init(answersOSC: false, unansweredKnocks: 3))
        let oscPort = wing.oscPort
        let link = MixerLinkController(timeout: .milliseconds(300), renewEvery: .milliseconds(100)) { endpoint, timeout in
            WingDriver(endpoint: endpoint, oscPort: oscPort, timeout: timeout)
        }
        let clock = ContinuousClock()
        let start = clock.now

        await link.connect(to: "127.0.0.1:\(wing.port)", usbChannelCount: 48)
        // Up now, or once it keeps trying: wait for it rather than check at once (#1223).
        #expect(await eventually(30) { link.identity != nil && link.sources.count == 48 }, "the Link came up")

        // One OSC timeout, not one per USB Channel: only the first OSC query was sent. The clock is only a hang guard,
        // loose enough for a busy CI runner (13.5 s seen there for a 0.3 s timeout).
        #expect(wing.queries.filter { $0 != "WING?" } == ["/io/out/USB/1/grp"])
        #expect(clock.now - start < .seconds(60), "no hang")
        #expect(link.identity == MixerIdentity(networkName: "FOH-WING", model: "ngc-full", firmware: "3.1.1"))
        #expect(link.sources.map(\.name) == (1...48).map { Source.fallback(usbChannel: $0).name })
        #expect(link.sources.allSatisfy { !$0.hasMixerName })
        // A few renewals, each knock answered: counted on the fake rather than timed, since a knock that misses the
        // short timeout on a busy runner takes the Link down until it tries again (#25).
        let knocks = wing.queries.filter { $0 == "WING?" }.count
        #expect(await eventually(30) { wing.queries.filter { $0 == "WING?" }.count >= knocks + 3 }, "renewals keep knocking")
        #expect(await eventually(30) { link.identity != nil && link.sources.count == 48 }, "still up")
    }
}
#endif
