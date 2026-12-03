#if canImport(Network)
import MixerLink
import OSC
import Testing

/// Switching an X32's or M32's inputs to the card for a virtual soundcheck, and putting them back (SoundcheckPlayer
/// #104), against the fake X32. Checked against the fake and the simulator's scene only: not yet confirmed on real
/// hardware.
@Suite("X32 USB returns")
struct X32USBReturnTests {
    static func driver(_ mixer: FakeXAirMixer, timeout: Duration = Loopback.replyTimeout) -> X32Driver {
        X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: timeout)
    }

    static func blocks(_ banks: [Int], table: X32InputBlocks.Table = .record) -> X32InputBlocks {
        X32InputBlocks(table: table, banks: Dictionary(uniqueKeysWithValues: banks.enumerated().map { ($0.offset, $0.element) }))
    }

    static func allInputs(_ onUSB: (Int) -> Bool) -> [Int: Bool] {
        Dictionary(uniqueKeysWithValues: (1...32).map { ($0, onUSB($0)) })
    }

    /// The sets the fake took, as "address=value".
    static func writes(_ mixer: FakeXAirMixer) -> [String] {
        mixer.writes.map { write in
            if case .int(let value) = write.value { "\(write.address)=\(value)" } else { write.address }
        }
    }

    @Test("Reads the four input blocks of a desk on its defaults: no input on USB, and no channel is asked anything")
    func readsDefaults() async throws {
        let mixer = try await FakeXAirMixer(.x32())

        let read = try await Self.driver(mixer).usbReturns()

        #expect(read.inputBlocks == Self.blocks([0, 1, 2, 3]))
        #expect(read.channels == Self.allInputs { _ in false })
        #expect(read.auxReturn == nil, "the X32 has no aux return switch")
        #expect(!mixer.queries.contains { $0.hasPrefix("/ch/") }, "only the routing is read")
    }

    @Test("Reads a desk partly on the card: an input is on USB only where its block takes its own card block")
    func readsCardBlocks() async throws {
        var state = FakeXAirMixer.State.x32()
        state.inputBlocks = [16, 1, 16, 4]   // CARD1-8, AN9-16, CARD1-8 again, AES50 A1-8
        let mixer = try await FakeXAirMixer(state)

        let read = try await Self.driver(mixer).usbReturns()

        #expect(read.inputBlocks == Self.blocks([16, 1, 16, 4]))
        #expect(read.channels == Self.allInputs { $0 <= 8 })
    }

    @Test("Switches by block from a desk that isn't on its defaults, and Restore puts back exactly what was read")
    func switchesAndRestores() async throws {
        var state = FakeXAirMixer.State.x32()
        state.inputBlocks = [4, 5, 2, 3]   // a stage box on AES50 A for inputs 1-16
        let mixer = try await FakeXAirMixer(state)
        let driver = Self.driver(mixer)

        let read = try await driver.usbReturns()
        let change = read.switchingOn(usbChannels: Set(1...12))
        await driver.setUSBReturns(change)

        #expect(await eventually { mixer.writes.count == 2 })
        #expect(Self.writes(mixer) == ["/config/routing/IN/1-8=16", "/config/routing/IN/9-16=17"],
                "two blocks, nothing else: no channel source, no card routing, not the Record/Play switch")
        let switched = try await driver.usbReturns()
        #expect(change.unconfirmed(in: switched).isEmpty)
        #expect(switched.channels == Self.allInputs { $0 <= 16 }, "13-16 went with their block")

        await driver.setUSBReturns(read.restoring(change))

        #expect(await eventually { mixer.writes.count == 4 })
        #expect(Self.writes(mixer).suffix(2) == ["/config/routing/IN/1-8=4", "/config/routing/IN/9-16=5"])
        #expect(try await driver.usbReturns() == read)
    }

    @Test("With the desk's Record/Play switch on Play, the Play table is read and written, and the switch is left alone")
    func playTable() async throws {
        var state = FakeXAirMixer.State.x32()
        state.routingSwitch = 1
        state.playBlocks = [16, 17, 0, 1]
        let mixer = try await FakeXAirMixer(state)
        let driver = Self.driver(mixer)

        let read = try await driver.usbReturns()
        #expect(read.inputBlocks == Self.blocks([16, 17, 0, 1], table: .play))
        #expect(read.channels == Self.allInputs { $0 <= 16 })

        let change = read.switchingOn(usbChannels: [1, 17])
        await driver.setUSBReturns(change)

        #expect(await eventually { mixer.writes.count == 1 })
        #expect(Self.writes(mixer) == ["/config/routing/PLAY/17-24=18"])
        let switched = try await driver.usbReturns()
        #expect(change.unconfirmed(in: switched).isEmpty)

        await driver.setUSBReturns(read.restoring(change))

        #expect(await eventually { mixer.writes.count == 2 })
        #expect(Self.writes(mixer).last == "/config/routing/PLAY/17-24=0")
        #expect(try await driver.usbReturns() == read)
    }

    @Test("Firmware that doesn't answer the Record/Play switch is read from its input table")
    func noRoutingSwitch() async throws {
        var state = FakeXAirMixer.State.x32()
        state.routingSwitch = nil
        state.playBlocks = nil
        state.inputBlocks = [16, 1, 2, 3]
        let mixer = try await FakeXAirMixer(state)

        // The one unanswered query is waited out, so the timeout is the short one for tests that wait on silence.
        let read = try await Self.driver(mixer, timeout: Loopback.mixedTimeout).usbReturns()

        #expect(read.inputBlocks == Self.blocks([16, 1, 2, 3]))
    }

    @Test("A Mixer that stops answering partway through a switch can't be read; back again, what didn't switch is named and Restore puts everything back")
    func stopsAnsweringMidSwitch() async throws {
        var state = FakeXAirMixer.State.x32()
        state.stopsAnsweringAfterWrites = 1   // it goes quiet as the first block lands
        let mixer = try await FakeXAirMixer(state)
        let driver = Self.driver(mixer, timeout: Loopback.mixedTimeout)

        let read = try await driver.usbReturns()
        let change = read.switchingOn(usbChannels: Set(1...16))
        await driver.setUSBReturns(change)
        #expect(await eventually { mixer.writes.count == 2 })

        await #expect(throws: MixerLinkProblem.noReply(host: "127.0.0.1")) { try await driver.usbReturns() }

        // The desk is back, and the second block never arrived.
        mixer.update {
            $0.answers = true
            $0.stopsAnsweringAfterWrites = nil
            $0.set["/config/routing/IN/9-16"] = nil
        }
        let readBack = try await driver.usbReturns()
        let off = change.unconfirmed(in: readBack)
        #expect(off.inputBlocks == X32InputBlocks(table: .record, banks: [1: 17]))
        #expect(off.summary == "Channels 9-16")

        await driver.setUSBReturns(read.restoring(change))

        #expect(await eventually { mixer.writes.count == 4 })
        #expect(try await driver.usbReturns() == read)
    }

    @Test("A routing with no blocks, as an X-Air's, writes nothing to an X32")
    func ignoresXAirRouting() async throws {
        let mixer = try await FakeXAirMixer(.x32())
        let driver = Self.driver(mixer)

        await driver.setUSBReturns(USBReturnRouting(channels: [1: true, 2: true], auxReturn: true))
        await driver.setUSBReturns(USBReturnRouting(inputBlocks: X32InputBlocks(table: .record, banks: [3: 19, 7: 16, 2: 99])))

        #expect(await eventually { !mixer.writes.isEmpty })
        #expect(Self.writes(mixer) == ["/config/routing/IN/25-32=19"], "and no block or bank the X32 doesn't have")
    }

    @Test("A routing with X32 blocks writes nothing to an X-Air, though it lists channels")
    func xAirIgnoresBlocks() async throws {
        let mixer = try await FakeXAirMixer()
        let driver = XAirDriver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)
        let x32Change = X32InputBlocksTests.read().switchingOn(usbChannels: Set(1...16))

        await driver.setUSBReturns(x32Change)
        await driver.setUSBReturns(USBReturnRouting(channels: [3: true]))

        #expect(await eventually { !mixer.writes.isEmpty })
        #expect(mixer.writes.map(\.address) == ["/ch/03/preamp/rtnsw"])
    }

    @Test("Found by its answer, an X32 or M32 switches and restores the same way, with no driver picked by hand",
          arguments: ["X32", "X32RACK", "M32", "M32R", "M32C"])
    func detected(model: String) async throws {
        var state = FakeXAirMixer.State.x32(model: model)
        state.inputBlocks = [0, 5, 2, 3]
        let mixer = try await FakeXAirMixer(state)
        let driver = DetectingMixerDriver(host: "127.0.0.1", ports: [mixer.port], timeout: Loopback.replyTimeout)

        let read = try await driver.usbReturns()   // identifies the Mixer first
        #expect(driver.family == .x32)
        #expect(read.inputBlocks == Self.blocks([0, 5, 2, 3]))

        let change = read.switchingOn(usbChannels: [9])
        await driver.setUSBReturns(change)
        #expect(await eventually { mixer.writes.count == 1 })
        #expect(Self.writes(mixer) == ["/config/routing/IN/9-16=17"])

        await driver.setUSBReturns(read.restoring(change))
        #expect(await eventually { mixer.writes.count == 2 })
        #expect(try await driver.usbReturns() == read)
        await #expect(throws: MixerLinkProblem.self) { try await driver.usbTrims() }
    }

    @Test("Found by its answer, an X-Air keeps its switch per input and its USB trims")
    func detectedXAir() async throws {
        var state = FakeXAirMixer.State()
        state.channels[4].usbReturn = 1
        state.channels[0].usbTrim = 0.25   // -9 dB
        let mixer = try await FakeXAirMixer(state)
        let driver = DetectingMixerDriver(host: "127.0.0.1", ports: [mixer.port], timeout: Loopback.replyTimeout)

        let read = try await driver.usbReturns()
        #expect(driver.family == .xAir)
        #expect(read.inputBlocks == nil)
        #expect(read.channels[5] == true && read.channels[1] == false && read.channels.count == 16)

        await driver.setUSBReturns(read.switchingOn(usbChannels: [1]))
        #expect(await eventually { mixer.writes.count == 1 })
        #expect(mixer.writes.map(\.address) == ["/ch/01/preamp/rtnsw"])

        #expect(try await driver.usbTrims().channels[1] == -9)
        await driver.setUSBTrims(USBReturnTrims(channels: [1: 0]))
        #expect(await eventually { mixer.writes.count == 2 })
        #expect(mixer.writes.last?.address == "/ch/01/preamp/rtntrim")
    }

    @Test("The simulator's X32 band scene: its 16 channels switch to the card in two blocks, and go back")
    func scene() async throws {
        let mixer = try await FakeXAirMixer(SimScene.x32("x32-band"))
        // The simulator answers no Record/Play switch, so each read waits that query out: the short timeout, two reads.
        let driver = Self.driver(mixer, timeout: Loopback.mixedTimeout)

        let read = try await driver.usbReturns()
        #expect(read.inputBlocks == Self.blocks([0, 1, 2, 3]))

        let change = read.switchingOn(usbChannels: Set(1...16))
        #expect(change.summary == "Channels 1-16")
        await driver.setUSBReturns(change)
        #expect(await eventually { mixer.writes.count == 2 })
        #expect(Self.writes(mixer) == ["/config/routing/IN/1-8=16", "/config/routing/IN/9-16=17"])

        await driver.setUSBReturns(read.restoring(change))
        #expect(await eventually { mixer.writes.count == 4 })
        #expect(try await driver.usbReturns() == read)
    }
}
#endif
