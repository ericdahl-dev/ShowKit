#if canImport(Network)
import Foundation
import MixerLink
import OSC
import Testing

/// Reading and writing what each USB Channel the Mixer sends carries (ShowRecorder #1400), against the fake mixers.
/// X Air reads are as probed on Eric's XR18 (firmware 1.26, ShowRecorder #20); X Air writes and every X32 address
/// are checked against the fakes only: not yet on a real desk, and the X32 has never been recorded from (ShowRecorder #199).
@Suite("USB routing control")
struct USBRoutingControlTests {
    static func xAir(_ mixer: FakeXAirMixer) -> XAirDriver {
        XAirDriver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)
    }

    static func x32(_ mixer: FakeXAirMixer) -> X32Driver {
        X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)
    }

    /// The sets the fake took, as "address=value".
    static func writes(_ mixer: FakeXAirMixer) -> [String] {
        mixer.writes.map { write in
            if case .int(let value) = write.value { "\(write.address)=\(value)" } else { write.address }
        }
    }

    static func xAirState(_ routing: [[Int32]]) -> FakeXAirMixer.State {
        var state = FakeXAirMixer.State()
        state.usbRouting = routing
        state.echoesSets = true   // as the real XR18: pushed back to a subscribed sender only
        return state
    }

    @Test("X Air: reads all 18 sends as [source, tap]")
    func xAirReads() async throws {
        var routing = (0..<18).map { [Int32($0), 0] }
        routing[4] = [4, 10]
        routing[17] = [37, 8]
        let mixer = try await FakeXAirMixer(Self.xAirState(routing))

        guard case .xAir(let read) = try await Self.xAir(mixer).usbRouting() else { Issue.record("not an X Air routing"); return }

        #expect(read.sends.count == 18)
        #expect(read.sends[1] == .init(source: 0, tap: 0))
        #expect(read.sends[5] == .init(source: 4, tap: 10))
        #expect(read.sends[18] == .init(source: 37, tap: 8))
        #expect(mixer.queries.filter { $0.hasPrefix("/routing/usb/") } == (1...18).map { String(format: "/routing/usb/%02d", $0) })
    }

    @Test("X Air: a Mixer that doesn't answer the routing throws rather than reading as empty")
    func xAirNoAnswer() async throws {
        var state = Self.xAirState((0..<18).map { [Int32($0), 0] })
        state.silentAddresses = ["/routing/usb/07"]
        let mixer = try await FakeXAirMixer(state)
        let driver = XAirDriver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: .milliseconds(300))

        await #expect(throws: MixerLinkProblem.self) { try await driver.usbRouting() }
    }

    @Test("X Air: writes each send's source and tap (src, then pos), reads it back, and Undo puts back what was read")
    func xAirWritesAndUndoes() async throws {
        let mainMix = (0..<18).map { [Int32(36 + $0 % 2), 10] }
        let mixer = try await FakeXAirMixer(Self.xAirState(mainMix))
        let driver = Self.xAir(mixer)

        let before = try await driver.usbRouting()
        let change = try #require(USBSendRouting.xAir(.standard(lastTwo: .inputs)).changes(from: before))
        let unconfirmed = try await driver.setUSBRouting(change)

        #expect(unconfirmed.isEmpty)
        #expect(Self.writes(mixer).prefix(4) == ["/routing/usb/01/src=0", "/routing/usb/01/pos=0", "/routing/usb/02/src=1", "/routing/usb/02/pos=0"])
        #expect(Self.writes(mixer).count == 36)
        #expect(try await driver.usbRouting() == .xAir(.standard(lastTwo: .inputs)))

        let undo = try #require(before.changes(from: try await driver.usbRouting()))
        #expect(try await driver.setUSBRouting(undo).isEmpty)
        #expect(try await driver.usbRouting() == before)
    }

    @Test("X Air: a send the Mixer doesn't take is returned as unconfirmed")
    func xAirUnconfirmed() async throws {
        let mixer = try await FakeXAirMixer(Self.xAirState((0..<18).map { [Int32(36 + $0 % 2), 0] }))
        mixer.update { $0.ignoredSets = ["/routing/usb/03/src"] }
        let driver = Self.xAir(mixer)

        let unconfirmed = try await driver.setUSBRouting(.xAir(.standard(lastTwo: .inputs)))

        guard case .xAir(let off) = unconfirmed else { Issue.record("not an X Air routing"); return }
        #expect(off.sends == [3: .init(source: 2, tap: 0)])
    }

    @Test("X Air: an X32 routing is refused and nothing is written")
    func xAirRefusesX32() async throws {
        let mixer = try await FakeXAirMixer(Self.xAirState((0..<18).map { [Int32($0), 0] }))
        await #expect(throws: MixerLinkProblem.self) { try await Self.xAir(mixer).setUSBRouting(.x32(.standard())) }
        #expect(mixer.writes.isEmpty)
    }

    @Test("X32: reads the four card blocks, and the user outs of a block on user outs")
    func x32Reads() async throws {
        var state = FakeXAirMixer.State.x32()
        state.cardBlocks = [0, 1, 2, 29]   // USB 25-32 from User Out 25-32
        for out in 25...32 { state.set[String(format: "/config/userrout/out/%02d", out)] = .int(0) }
        state.set["/config/userrout/out/25"] = .int(25)
        let mixer = try await FakeXAirMixer(state)

        guard case .x32(let read) = try await Self.x32(mixer).usbRouting() else { Issue.record("not an X32 routing"); return }

        #expect(read.cardBlocks == [0: 0, 1: 1, 2: 2, 3: 29])
        #expect(read.userOuts == [25: 25, 26: 0, 27: 0, 28: 0, 29: 0, 30: 0, 31: 0, 32: 0])
        #expect(read.channels[24].source == .localInput(25))
        #expect(read.channels[25].source == .off)
        #expect(!mixer.queries.contains("/config/userrout/out/01"), "only the user outs a card block carries are read")
    }

    @Test("X32: writes the standard routing by block, confirms it, and Undo puts back the blocks and user outs read")
    func x32WritesAndUndoes() async throws {
        var state = FakeXAirMixer.State.x32()
        state.cardBlocks = [20, 20, 20, 29]
        for out in 25...32 { state.set[String(format: "/config/userrout/out/%02d", out)] = .int(0) }
        let mixer = try await FakeXAirMixer(state)
        let driver = Self.x32(mixer)

        let before = try await driver.usbRouting()
        let change = try #require(USBSendRouting.x32(.standard()).changes(from: before))
        #expect(try await driver.setUSBRouting(change).isEmpty)
        #expect(Self.writes(mixer) == ["/config/routing/CARD/1-8=0", "/config/routing/CARD/9-16=1",
                                       "/config/routing/CARD/17-24=2", "/config/routing/CARD/25-32=3"])
        #expect(try await driver.usbRouting() == .x32(.standard()))

        let undo = try #require(before.changes(from: try await driver.usbRouting()))
        #expect(try await driver.setUSBRouting(undo).isEmpty)
        #expect(try await driver.usbRouting() == before)
    }

    @Test("X32: reads the user ins of a block on user ins; one set to OFF carries nothing")
    func x32ReadsUserIns() async throws {
        var state = FakeXAirMixer.State.x32()
        state.cardBlocks = [32, 1, 2, 3]   // USB 1-8 from User In 1-8
        for input in 1...8 { state.set[String(format: "/config/userrout/in/%02d", input)] = .int(0) }
        state.set["/config/userrout/in/01"] = .int(5)
        let mixer = try await FakeXAirMixer(state)

        guard case .x32(let read) = try await Self.x32(mixer).usbRouting() else { Issue.record("not an X32 routing"); return }

        #expect(read.userIns == [1: 5, 2: 0, 3: 0, 4: 0, 5: 0, 6: 0, 7: 0, 8: 0])
        #expect(read.channels[0].source == .localInput(5))
        #expect(read.channels[0].tap == .rawInput)
        #expect(read.channels[1].source == .off)
        #expect(read.channels[1].tap == nil)
        #expect(read.userOuts.isEmpty)
    }

    @Test("X32: a user out the desk doesn't take, for a block not on user outs, is read back and returned unconfirmed")
    func x32UnconfirmedUserOut() async throws {
        var state = FakeXAirMixer.State.x32()
        for out in 1...2 { state.set[String(format: "/config/userrout/out/%02d", out)] = .int(0) }
        state.ignoredSets = ["/config/userrout/out/02"]
        let mixer = try await FakeXAirMixer(state)

        let unconfirmed = try await Self.x32(mixer).setUSBRouting(.x32(X32CardRouting(userOuts: [1: 1, 2: 2])))

        #expect(unconfirmed == .x32(X32CardRouting(userOuts: [2: 2])))
        #expect(mixer.queries.contains("/config/userrout/out/02"), "read back though no card block carries it")
    }

    @Test("Through the detecting driver: reads and writes go to the found Mixer's own driver")
    func detecting() async throws {
        let mixer = try await FakeXAirMixer(Self.xAirState((0..<18).map { [Int32(36 + $0 % 2), 0] }))
        let driver = DetectingMixerDriver(host: "127.0.0.1", ports: [mixer.port], timeout: Loopback.replyTimeout)

        #expect(try await driver.setUSBRouting(.xAir(.standard(lastTwo: .inputs))).isEmpty)
        #expect(try await driver.usbRouting() == .xAir(.standard(lastTwo: .inputs)))
    }
}

/// The wrong-routing scenes (ShowRecorder #1400), loaded through `SimScene` as the simulator would load them.
@Suite("mixer-sim scenes: wrong USB routing")
struct SimSceneUSBRoutingTests {
    @Test("XR18: every USB Channel carries the main mix")
    func xAirMainMix() async throws {
        let mixer = try await FakeXAirMixer(SimScene.xAir("xr18-usb-main-mix"))
        let routing = try await USBRoutingControlTests.xAir(mixer).usbRouting()
        #expect(routing.channels.count == 18)
        #expect(routing.channels.allSatisfy { $0.source == .mainLeft || $0.source == .mainRight })
        #expect(routing.channels.first?.source == .mainLeft)
        #expect(routing.channels.last?.source == .mainRight)
    }

    @Test("XR18: USB 5 is taken after the fader, USB 6 before it but following the mute; the rest are on the standard routing")
    func xAirPostFader() async throws {
        let mixer = try await FakeXAirMixer(SimScene.xAir("xr18-usb-post-fader"))
        let routing = try await USBRoutingControlTests.xAir(mixer).usbRouting()
        let channels = routing.channels
        #expect(channels[4].source == .channel(5))
        #expect(channels[4].tap == USBTapPoint(isAfterFader: true, followsMute: true))
        #expect(channels[5].tap == USBTapPoint(isAfterFader: false, followsMute: true))
        #expect(channels.indices.filter { $0 != 4 && $0 != 5 }.allSatisfy { channels[$0].tap == USBTapPoint(isAfterFader: false, followsMute: false) })
        #expect(routing.changes(from: routing)?.isEmpty == true)
        #expect(USBSendRouting.xAir(.standard(lastTwo: .inputs)).changes(from: routing)?.channels.map(\.usbChannel) == [5, 6])
    }

    @Test("XR18: every USB Channel carries its own input at the PRE tap, which reads as before the fader and not following the mute")
    func xAirPreTap() async throws {
        let mixer = try await FakeXAirMixer(SimScene.xAir("xr18-usb-pre-tap"))
        let routing = try await USBRoutingControlTests.xAir(mixer).usbRouting()
        let channels = routing.channels
        #expect(channels.count == 18)
        #expect(channels.allSatisfy { $0.tap == USBTapPoint(isAfterFader: false, followsMute: false) })
        #expect(channels.prefix(16).map(\.source) == (1...16).map { .channel($0) })
        // PRE and the factory AIN tap both read as (false, false); this pins the scene as different from AIN.
        #expect(USBSendRouting.xAir(.standard(lastTwo: .inputs)).changes(from: routing)?.channels.map(\.usbChannel) == Array(1...18))
    }

    @Test("X32: USB 25-32 carry nothing (card block on User Out 25-32, every one OFF)")
    func x32UpperEmpty() async throws {
        let mixer = try await FakeXAirMixer(SimScene.x32("x32-usb-upper-empty"))
        let routing = try await USBRoutingControlTests.x32(mixer).usbRouting()
        let channels = routing.channels
        #expect(channels.count == 32)
        #expect(channels.prefix(24).map(\.source) == (1...24).map { .localInput($0) })
        #expect(channels.suffix(8).allSatisfy { $0.source == .off && $0.tap == nil })
    }

    @Test("The X Air loader reads usb_routing and osc as the simulator does, and still refuses keys it doesn't read")
    func loaderKeys() throws {
        let json = #"{"family": "xair", "usb_routing": [{"usb": 18, "source": 26, "tap": 4}, {"usb": 2, "source": 36}], "osc": {"/config/mute/1": 1}}"#
        let state = try SimScene.xAir(json: Data(json.utf8))
        #expect(state.usbRouting?[17] == [26, 4])
        #expect(state.usbRouting?[1] == [36, 0], "a tap left out is 0 (AIN), as in the simulator")
        #expect(state.usbRouting?[0] == [0, 0])
        #expect(state.set["/config/mute/1"] == .int(1))
        #expect(throws: SimScene.UnreadKey.self) { try SimScene.xAir(json: Data(#"{"family": "xair", "remove": ["/routing/usb/*"]}"#.utf8)) }
    }
}
#endif
