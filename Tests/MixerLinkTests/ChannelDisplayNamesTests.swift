import Testing

@testable import MixerLink

/// The icon number Mixing Station adds to an X Air channel name (ShowRecorder #1386). Pure, so it runs on Linux too.
/// Names here are made up.
@Suite("Channel display names: the icon suffix on an X Air")
struct ChannelDisplayNamesTests {
    static func shown(_ names: [String], _ family: ChannelNameFamily = .xAir) -> [String] {
        ChannelDisplayNames.displayNames(for: names, family: family)
    }

    @Test("One suffix goes: _ and 1 or 2 digits", arguments: [
        ("vibes_16", "vibes"),
        ("tom_2_17", "tom_2"),
        ("tom_2_14", "tom_2"),
        ("tom_2", "tom"),
        ("Mic_2", "Mic"),
        ("Mic_02", "Mic"),
        ("Bass Gtr_5", "Bass Gtr"),
        ("a_1", "a"),
    ])
    func stripped(raw: String, shown: String) {
        #expect(Self.shown([raw]) == [shown])
    }

    @Test("Only one suffix is ever stripped")
    func onlyOne() {
        #expect(Self.shown(["tom_2_17"]) == ["tom_2"])
        #expect(Self.shown(["x_1_2_3"]) == ["x_1_2"])
    }

    @Test("A name that doesn't fit the rule stays raw", arguments: [
        "_16",         // nothing would be left
        "_1",
        "__16",        // the character before the suffix is also _
        "a__5",
        "vibes_123",   // 3 digits
        "vibes_1234",
        "vibes16",     // no underscore
        "vibes_",
        "vibes_a1",
        "vibes_1a",
        "vibes_١٦",    // not ASCII digits
        "Kick",
        "",
    ])
    func raw(name: String) {
        #expect(Self.shown([name]) == [name])
    }

    @Test("Two names that would both become one stay raw")
    func collideWithEachOther() {
        #expect(Self.shown(["tom_1", "tom_2"]) == ["tom_1", "tom_2"])
        #expect(Self.shown(["tom_1_5", "tom_1_6"]) == ["tom_1_5", "tom_1_6"])
    }

    @Test("Names that don't collide are decided one by one")
    func independent() {
        #expect(Self.shown(["vibes_16", "kick_2"]) == ["vibes", "kick"])
        #expect(Self.shown(["vibes_16", "tom_1", "tom_2", "kick_2"]) == ["vibes", "tom_1", "tom_2", "kick"])
    }

    @Test("A name would become another channel's name as it is: it stays raw, whichever comes first")
    func collideWithUnsuffixed() {
        #expect(Self.shown(["kick", "kick_2"]) == ["kick", "kick_2"])
        #expect(Self.shown(["kick_2", "kick"]) == ["kick_2", "kick"])
    }

    @Test("Stripping is checked against the other channels' final names, not their raw ones")
    func againstFinalNames() {
        // "tom_2_17" would become "tom_2", but "tom_2" itself shows as "tom": no clash, both strip.
        #expect(Self.shown(["tom_2_17", "tom_2"]) == ["tom_2", "tom"])
        // "tom_2" can't strip (a channel called "tom" exists), so "tom_2_17" can't become "tom_2".
        #expect(Self.shown(["tom", "tom_2", "tom_2_17"]) == ["tom", "tom_2", "tom_2_17"])
    }

    @Test("Capitals don't tell two names apart: Stem files on a case-insensitive disk would collide")
    func caseInsensitive() {
        #expect(Self.shown(["Kick", "kick_2"]) == ["Kick", "kick_2"])
        #expect(Self.shown(["kick", "KICK_2"]) == ["kick", "KICK_2"])
        #expect(Self.shown(["Mic_1", "mic_2"]) == ["Mic_1", "mic_2"])
        // A different spelling, not just different capitals, is a different name.
        #expect(Self.shown(["Kick In", "kick_2"]) == ["Kick In", "kick"])
    }

    @Test("The same raw name twice (one channel on two USB Channels) is one name, not a clash")
    func sameChannelTwice() {
        #expect(Self.shown(["vibes_16", "vibes_16"]) == ["vibes", "vibes"])
        #expect(Self.shown(["kick", "kick", "kick_2"]) == ["kick", "kick", "kick_2"])
    }

    @Test("Names at the X Air's 12-character limit")
    func atTheLimit() {
        #expect(Self.shown(["ABCDEFGHI_16"]) == ["ABCDEFGHI"])       // 12 characters
        #expect(Self.shown(["ABCDEFGHIJK_1"]) == ["ABCDEFGHIJK"])    // 13 bytes can't be written, but can be read
        #expect(Self.shown(["ABCDEFGH_123"]) == ["ABCDEFGH_123"])    // 12 characters, 3 digits
        #expect(Self.shown(["ABCDEFGHIJKL"]) == ["ABCDEFGHIJKL"])
        #expect(Self.shown(["ABCDEFGHI_16", "ABCDEFGHI_17"]) == ["ABCDEFGHI_16", "ABCDEFGHI_17"])
    }

    @Test("A 16-character name, as the names of other desks can be")
    func sixteen() {
        #expect(Self.shown(["ABCDEFGHIJKLM_16"]) == ["ABCDEFGHIJKLM"])
        #expect(Self.shown(["ABCDEFGHIJKL_123"]) == ["ABCDEFGHIJKL_123"])
    }

    @Test("Accents and other letters are kept; the digits must be ASCII")
    func nonASCII() {
        #expect(Self.shown(["Café_3"]) == ["Café"])
        #expect(Self.shown(["Ünder_16", "ünder_2"]) == ["Ünder_16", "ünder_2"], "Ü and ü are the same letter in two cases")
        #expect(Self.shown(["Ünder_16", "Under_2"]) == ["Ünder", "Under"])
    }

    @Test("Fullwidth digits are not ASCII digits: the name stays raw")
    func fullwidthDigits() {
        #expect(Self.shown(["vibes_１６"]) == ["vibes_１６"])
    }

    @Test("A trailing space after the suffix keeps the name raw; a space before the suffix stays in the name")
    func spaces() {
        #expect(Self.shown(["vibes_16 "]) == ["vibes_16 "])
        #expect(Self.shown(["vibes _16"]) == ["vibes "])
    }

    @Test("Names that differ only in capitals but are raw-equal ignoring case are one name, so both are cut (as the raw names would collide anyway)")
    func capitalsOfTheSameRawName() {
        #expect(Self.shown(["Vibes_16", "vibes_16"]) == ["Vibes", "vibes"])
    }

    @Test("Every other family shows names as the Mixer has them", arguments: [
        ["vibes_16"], ["tom_2_17"], ["tom_2"], ["Mic_2"], ["tom_1", "tom_2"], ["kick", "kick_2"], ["_16"], ["__16"], ["vibes_123"],
        ["ABCDEFGHI_16"], ["vibes_16", "kick_2"],
    ])
    func otherFamilies(names: [String]) {
        #expect(Self.shown(names, .other) == names)
    }

    @Test("An empty list and a list of one")
    func small() {
        #expect(Self.shown([]) == [])
        #expect(Self.shown(["x"]) == ["x"])
    }
}

#if canImport(Network)
import OSC

/// The Sources an X Air driver reads, with the icon number Mixing Station adds (ShowRecorder #1386), against the fake
/// mixers. Runs on macOS CI only.
@Suite("Source display names against the fake mixers")
struct SourceDisplayNameTests {
    @Test("An X Air's Sources keep their raw name and show the name without the icon number")
    func xAir() async throws {
        var state = FakeXAirMixer.State()
        state.channels[0] = .init(name: "vibes_16", color: 1)
        state.channels[1] = .init(name: "tom_2_17", color: 1)
        state.channels[2] = .init(name: "kick", color: 1)
        state.channels[3] = .init(name: "kick_2", color: 1)
        let mixer = try await FakeXAirMixer(state)
        let driver = XAirDriver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)

        let sources = try await driver.sources(usbChannelCount: 4)

        #expect(sources.map(\.name) == ["vibes_16", "tom_2_17", "kick", "kick_2"])
        #expect(sources.map(\.displayName) == ["vibes", "tom_2", "kick", "kick_2"])
    }

    @Test("An X32's Sources show the name the Mixer has")
    func x32() async throws {
        var state = FakeXAirMixer.State.x32()
        state.channels[0].name = "vibes_16"
        state.channels[1].name = "tom_2"
        let mixer = try await FakeXAirMixer(state)
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)

        let sources = try await driver.sources(usbChannelCount: 2)

        #expect(sources.map(\.displayName) == ["vibes_16", "tom_2"])
    }

    @Test("Source.apply sets displayName from the whole list and leaves name alone")
    func apply() {
        var sources = ["vibes_16", "tom_1", "tom_2", "USB 05"].map { Source(name: $0, color: .off) }
        ChannelDisplayNames.apply(to: &sources, family: .xAir)
        #expect(sources.map(\.name) == ["vibes_16", "tom_1", "tom_2", "USB 05"])
        #expect(sources.map(\.displayName) == ["vibes", "tom_1", "tom_2", "USB 05"])
        ChannelDisplayNames.apply(to: &sources, family: .other)
        #expect(sources.map(\.displayName) == sources.map(\.name))
    }
}
#endif
