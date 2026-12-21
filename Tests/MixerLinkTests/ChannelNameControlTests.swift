import Testing

@testable import MixerLink

/// The longest name a Behringer desk keeps on a channel (#71): pure, so it runs on Linux too.
@Suite("Channel names: what can be written")
struct MixerChannelNameTests {
    @Test("A channel name holds 12 characters")
    func maxLength() {
        #expect(MixerChannelName.maxLength == 12)
    }

    @Test("Up to 12 characters can be written, and the empty name too (an unnamed channel is restored as \"\")",
          arguments: ["", "MixerCheck", "Kick", "ABCDEFGHIJKL", "Lead Vox 1 L"])
    func writable(name: String) {
        #expect(MixerChannelName.isWritable(name))
    }

    @Test("13 characters or more are refused", arguments: ["ABCDEFGHIJKLM", "Lead Vocal Mic", String(repeating: "x", count: 40)])
    func tooLong(name: String) {
        #expect(!MixerChannelName.isWritable(name))
    }

    @Test("Characters beyond ASCII count by the bytes the desk stores, so a name that would be cut short is refused")
    func bytes() {
        #expect(MixerChannelName.isWritable("Café"))
        #expect(!MixerChannelName.isWritable("Ééééééé"), "7 characters, 14 bytes")
    }
}

#if canImport(Network)
import Foundation
import OSC

/// Reading and writing a channel's name at `/ch/NN/config/name` (#71), against the fake mixers: the X Air's 16 input
/// channels, the X32's 32, and through the detecting driver. The address and its string value are the ones Bitfocus
/// Companion's X Air and X32 modules and Maillot's X32 emulator use, and the drivers already read names there from real
/// desks; the write is checked against the fakes only.
@Suite("Channel name control")
struct ChannelNameControlTests {
    static func xAirState(echoesSets: Bool = false) -> FakeXAirMixer.State {
        var state = FakeXAirMixer.State()
        state.channels[2].name = "Kick"
        state.echoesSets = echoesSets
        state.echoesSetsWithoutArguments = echoesSets
        return state
    }

    static func x32State() -> FakeXAirMixer.State {
        var state = FakeXAirMixer.State.x32()
        state.channels[2].name = "Kick"
        state.channels[31].name = "Talkback"
        return state
    }

    static func xAir(_ mixer: FakeXAirMixer) -> XAirDriver {
        XAirDriver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)
    }

    static func x32(_ mixer: FakeXAirMixer) -> X32Driver {
        X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)
    }

    /// The names the fake was sent, as "address=name".
    static func nameWrites(_ mixer: FakeXAirMixer) -> [String] {
        mixer.writes.compactMap { write in
            if case .string(let name) = write.value { "\(write.address)=\(name)" } else { nil }
        }
    }

    /// Reads channel 3, renames it, reads it back, then puts the name back and reads that back.
    static func readSetReadRestore(_ driver: any ChannelNameControl, _ mixer: FakeXAirMixer) async throws {
        #expect(try await driver.channelName(3) == "Kick")
        #expect(try await driver.setChannelName("MixerCheck", of: 3) == "MixerCheck")
        #expect(try await driver.channelName(3) == "MixerCheck")
        #expect(try await driver.setChannelName("Kick", of: 3) == "Kick")
        #expect(try await driver.channelName(3) == "Kick")
        #expect(nameWrites(mixer) == ["/ch/03/config/name=MixerCheck", "/ch/03/config/name=Kick"])
        #expect(mixer.queries.filter { $0 == "/ch/03/config/name" }.count == 5)
    }

    @Test("X Air: reads, sets, then reads /ch/03/config/name back, and puts the name back")
    func xAir() async throws {
        let mixer = try await FakeXAirMixer(Self.xAirState())
        let driver = Self.xAir(mixer)
        #expect(driver.nameableChannelCount == 16)
        try await Self.readSetReadRestore(driver, mixer)
    }

    @Test("X Air that sends sets back, pushed with their value as a real XR18 does or with no arguments: never read as the name")
    func xAirEchoes() async throws {
        let mixer = try await FakeXAirMixer(Self.xAirState(echoesSets: true))
        try await Self.readSetReadRestore(Self.xAir(mixer), mixer)
    }

    @Test("X32: reads, sets, then reads /ch/03/config/name back, and channel 32's address is zero-padded too")
    func x32() async throws {
        let mixer = try await FakeXAirMixer(Self.x32State())
        let driver = Self.x32(mixer)
        #expect(driver.nameableChannelCount == 32)
        try await Self.readSetReadRestore(driver, mixer)
        #expect(try await driver.channelName(32) == "Talkback")
        #expect(mixer.queries.contains("/ch/32/config/name"))
    }

    @Test("X32 that echoes every set")
    func x32Echoes() async throws {
        var state = Self.x32State()
        state.echoesSets = true
        state.echoesSetsWithoutArguments = true
        let mixer = try await FakeXAirMixer(state)
        try await Self.readSetReadRestore(Self.x32(mixer), mixer)
    }

    @Test("An unnamed channel's empty name is read, and written back, as \"\"")
    func emptyName() async throws {
        let mixer = try await FakeXAirMixer(Self.xAirState())
        let driver = Self.xAir(mixer)
        #expect(try await driver.channelName(5) == "")
        #expect(try await driver.setChannelName("MixerCheck", of: 5) == "MixerCheck")
        #expect(try await driver.setChannelName("", of: 5) == "")
        #expect(try await driver.channelName(5) == "")
    }

    @Test("A name longer than 12 characters is refused, and nothing is sent")
    func refusesLongName() async throws {
        let mixer = try await FakeXAirMixer(Self.xAirState())
        await #expect(throws: MixerLinkProblem.self) { try await Self.xAir(mixer).setChannelName("ABCDEFGHIJKLM", of: 3) }
        #expect(mixer.writes.isEmpty)
    }

    @Test("The refusal counts bytes, as the check does, so a short name with a dash that takes three explains itself")
    func refusalSaysBytes() async throws {
        let mixer = try await FakeXAirMixer(Self.xAirState())
        await #expect(throws: MixerLinkProblem.other("A channel name holds at most 12 bytes (12 plain letters; \"é\" takes two)")) {
            try await Self.xAir(mixer).setChannelName("Lead–Vocals", of: 3)
        }
        #expect(mixer.writes.isEmpty)
    }

    @Test("A channel the Mixer doesn't have is refused, and nothing is sent or asked", arguments: [0, 17, -1])
    func refusesChannel(channel: Int) async throws {
        let mixer = try await FakeXAirMixer(Self.xAirState())
        let driver = Self.xAir(mixer)
        await #expect(throws: MixerLinkProblem.self) { try await driver.setChannelName("MixerCheck", of: channel) }
        await #expect(throws: MixerLinkProblem.self) { try await driver.channelName(channel) }
        #expect(mixer.writes.isEmpty)
        #expect(!mixer.queries.contains { $0.hasSuffix("/config/name") })
    }

    @Test("A write the Mixer takes no notice of reads back the old name, so the caller sees it didn't land")
    func unconfirmed() async throws {
        var state = Self.xAirState()
        state.ignoredSets = ["/ch/03/config/name"]
        let mixer = try await FakeXAirMixer(state)
        #expect(try await Self.xAir(mixer).setChannelName("MixerCheck", of: 3) == "Kick")
    }

    @Test("Through the detecting driver: an X Air's channels, once it's found, and the write goes to its driver")
    func detectingXAir() async throws {
        let mixer = try await FakeXAirMixer(Self.xAirState())
        let driver = DetectingMixerDriver(host: "127.0.0.1", ports: [mixer.port], timeout: Loopback.replyTimeout)
        #expect(driver.nameableChannelCount == 0, "nothing found yet")
        try await Self.readSetReadRestore(driver, mixer)
        #expect(driver.nameableChannelCount == 16)
    }

    @Test("Through the detecting driver: an X32 behind the X Air's port gets the X32's 32 channels")
    func detectingX32() async throws {
        let mixer = try await FakeXAirMixer(Self.x32State())
        let driver = DetectingMixerDriver(host: "127.0.0.1", ports: [mixer.port], timeout: Loopback.replyTimeout)
        _ = try await driver.identify()
        #expect(driver.family == .x32)
        #expect(driver.nameableChannelCount == 32)
        try await Self.readSetReadRestore(driver, mixer)
        #expect(try await driver.channelName(32) == "Talkback")
    }

    @Test("The WING doesn't name channels through this")
    func wing() {
        let driver: Any = WingDriver(endpoint: MixerEndpoint(host: "127.0.0.1", port: 2222))
        #expect(!(driver is any ChannelNameControl))
    }
}
#endif
