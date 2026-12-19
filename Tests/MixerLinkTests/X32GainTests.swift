#if canImport(Network)
import AutoGain
@testable import MixerLink
import OSC
import Testing

/// Setting an X32 channel's preamp gain, with Mix Hold's compensation (#392).
@Suite("X32 gain")
struct X32GainTests {
    @Test("A channel's preamp is the one the X32 reports for it; a channel with none (a digital source) has none")
    func preampOfAChannel() async throws {
        var state = FakeXAirMixer.State.x32()
        state.headampOfChannel[4] = 37        // channel 5 on an AES50 A stage box input
        state.headampOfChannel[9] = -1        // channel 10 on a card input: no preamp
        let mixer = try await FakeXAirMixer(state)
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)

        #expect(try await driver.headamp(ofChannel: 1) == 0)
        #expect(try await driver.headamp(ofChannel: 5) == 37)
        #expect(try await driver.headamp(ofChannel: 10) == nil)
    }

    @Test("Reads a channel's Mix Hold state in dB: thresholds, fader, mono, and its sends with pre or post")
    func readsMixHoldState() async throws {
        var state = FakeXAirMixer.State.x32()
        var kick = state.channels[0]
        kick.gateThreshold = 0.5375          // -37.0 dB
        kick.compressorThreshold = 0.475     // -31.5 dB
        kick.fader = 0.75                    // 0 dB
        kick.monoLevel = 0                   // -oo (-90)
        kick.sendLevels[0] = 0.375           // -20 dB
        kick.sendLevels[1] = 0.53125         // -8.75 dB
        kick.sendTypes[0] = 3                // sends 1-2: PRE
        state.channels[0] = kick
        let mixer = try await FakeXAirMixer(state)
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)

        let read = try await driver.mixHoldState(ofChannel: 1)

        #expect(read.channel == 1)
        #expect(read.gateThresholdDb == -37.0)
        #expect(read.compressorThresholdDb == -31.5)
        #expect(abs((read.mainFaderDb ?? 99) - 0) < 0.05, "0 dB isn't on one of the fader's 1024 steps; the nearest is -0.01 dB")
        #expect(read.otherMainsDb == [1: -90])
        #expect(read.sends.first { $0.bus == 1 } == MixHold.Send(bus: 1, levelDb: -20, preFader: true))
        #expect(read.sends.first { $0.bus == 2 } == MixHold.Send(bus: 2, levelDb: -8.75, preFader: true))
        #expect(read.sends.first { $0.bus == 3 }?.preFader == false, "sends 3-4 are POST")
        #expect(read.sends.count == 16)
    }

    @Test("Finds gates and compressors keyed from a channel's input; a key of 0 (own signal) never counts")
    func keyedFromAChannel() async throws {
        var state = FakeXAirMixer.State.x32()
        state.channels[1].compressorKey = 1          // channel 2's compressor keyed from In01 (the kick)
        state.channels[1].compressorThreshold = 0.4333  // -34 dB
        state.channels[2].gateKey = 1                // channel 3's gate keyed from In01
        state.channels[2].gateThreshold = 0.5        // -40 dB
        state.channels[3].gateKey = 2                // channel 4 keyed from In02: not ours
        let mixer = try await FakeXAirMixer(state)  // every other key is 0 (own signal)
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)

        let keyed = try await driver.keyedDynamics(from: 1)

        #expect(Set(keyed) == [
            MixHold.KeyedDynamics(channel: 2, dynamics: .compressor, thresholdDb: -34, keyChannel: 1),
            MixHold.KeyedDynamics(channel: 3, dynamics: .gate, thresholdDb: -40, keyChannel: 1),
        ])
    }

    @Test("A channel with no input (source off) keys nothing, even though every other key reads 0")
    func noInputKeysNothing() async throws {
        var state = FakeXAirMixer.State.x32()
        state.channels[0].inputSource = 0
        let mixer = try await FakeXAirMixer(state)
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)

        #expect(try await driver.keyedDynamics(from: 1).isEmpty)
    }

    /// Channel 1 as on the emulator check (2026-10-12): gain -12, gate -37, compressor -31.5, fader -4.2, PRE sends
    /// -20 and -8.75, and channel 2's compressor keyed from In01 at -34.
    static func kickDesk() -> FakeXAirMixer.State {
        var state = FakeXAirMixer.State.x32()
        state.headampGains[0] = 0                     // -12 dB
        state.channels[0].gateThreshold = 0.5375      // -37
        state.channels[0].compressorThreshold = 0.475 // -31.5
        state.channels[0].fader = 0.6461              // about -4.2
        state.channels[0].sendLevels[0] = 0.375       // -20
        state.channels[0].sendLevels[1] = 0.53125     // -8.75
        state.channels[0].sendTypes[0] = 3            // PRE
        state.channels[1].compressorKey = 1
        state.channels[1].compressorThreshold = 0.4333 // -34
        return state
    }

    @Test("+6 dB: the gain and every compensation are written on the X32's own steps, and the result says what it holds")
    func applyMixHold() async throws {
        let mixer = try await FakeXAirMixer(Self.kickDesk())
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)

        let result = try await driver.applyMixHold(channel: 1, gainChangeDb: 6)

        #expect(result.headamp == 0)
        #expect(result.fromGainDb == -12 && result.toGainDb == -6)
        #expect(result.held[MixHold.Setting(channel: 1, parameter: .gateThreshold)] == -31)
        #expect(result.held[MixHold.Setting(channel: 1, parameter: .compressorThreshold)] == -25.5)
        #expect(result.held[MixHold.Setting(channel: 1, parameter: .send(1))] == -26)
        #expect(result.held[MixHold.Setting(channel: 2, parameter: .compressorThreshold)] == -28)
        let send2 = try #require(result.held[MixHold.Setting(channel: 1, parameter: .send(2))])
        #expect(abs(send2 - -14.75) <= 0.25, "a step next to -14.75")
        #expect(X32Values.level.snap(send2) == send2, "on a step")
        let after = try await driver.mixHoldState(ofChannel: 1)
        #expect(after.gateThresholdDb == -31, "read back as written")
        #expect(after.sends.first { $0.bus == 2 }?.levelDb == send2)
        #expect(mixer.writes.allSatisfy { $0.address.hasPrefix("/ch/") || $0.address.hasPrefix("/headamp/") })
    }

    @Test("Undo puts back every value exactly as it was, gain included")
    func undoMixHold() async throws {
        let mixer = try await FakeXAirMixer(Self.kickDesk())
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)
        let before = try await driver.mixHoldState(ofChannel: 1)

        let result = try await driver.applyMixHold(channel: 1, gainChangeDb: 6)
        try await driver.undo(result)

        #expect(try await driver.mixHoldState(ofChannel: 1) == before)
        #expect(try await driver.keyedDynamics(from: 1).first?.thresholdDb == -34)
        #expect(try await driver.gainDb(ofHeadamp: 0) == -12)
    }

    @Test("A rollback that must not overwrite a moved preamp writes nothing and says so; a plain Undo still puts it back (#670)")
    func guardedUndoRefusesAMovedPreamp() async throws {
        let mixer = try await FakeXAirMixer(Self.kickDesk())
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)
        let step = try await driver.applyMixHold(channel: 1, gainChangeDb: 6)
        // Something else (clip protection) turns the same preamp down afterwards.
        _ = try await driver.applyMixHold(channel: 1, gainChangeDb: -3)
        let gainBefore = try await driver.gainDb(ofHeadamp: 0)
        let writesBefore = mixer.writes.count

        do {
            try await driver.undo(step, ifUnmoved: true)
            Issue.record("the rollback wrote over a gain that had moved since")
        } catch {
            #expect(error == .gainMovedSinceStep)
        }
        #expect(try await driver.gainDb(ofHeadamp: 0) == gainBefore)
        #expect(mixer.writes.count == writesBefore, "nothing was written")

        try await driver.undo(step)   // the operator's Undo is not guarded
        #expect(try await driver.gainDb(ofHeadamp: 0) == -12)
    }

    @Test("Two steps rolled back newest first, nothing moved since: each guarded undo finds the preamp where its step left it (#670)")
    func guardedUndoTwoSteps() async throws {
        let mixer = try await FakeXAirMixer(Self.kickDesk())
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)
        let older = try await driver.applyMixHold(channel: 1, gainChangeDb: 6)
        let newer = try await driver.applyMixHold(channel: 1, gainChangeDb: 3)
        #expect(older.toGainDb == newer.fromGainDb)
        try await driver.undo(newer, ifUnmoved: true)
        try await driver.undo(older, ifUnmoved: true)
        #expect(try await driver.gainDb(ofHeadamp: 0) == -12)
    }

    @Test("A guarded undo of a step nothing has moved since, or of a step the Mixer stopped partway through, puts it back (#670)")
    func guardedUndoWhenUnmovedOrPartial() async throws {
        let mixer = try await FakeXAirMixer(Self.kickDesk())
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)
        let step = try await driver.applyMixHold(channel: 1, gainChangeDb: 6)
        try await driver.undo(step, ifUnmoved: true)
        #expect(try await driver.gainDb(ofHeadamp: 0) == -12)

        var partial = try await driver.applyMixHold(channel: 1, gainChangeDb: 6)
        _ = try await driver.applyMixHold(channel: 1, gainChangeDb: -3)
        partial.isPartial = true   // where the gain is now isn't known, so it is put back anyway
        try await driver.undo(partial, ifUnmoved: true)
        #expect(try await driver.gainDb(ofHeadamp: 0) == -12)
    }

    @Test("A channel with no preamp can't have its gain set, and says why")
    func noPreamp() async throws {
        var state = Self.kickDesk()
        state.headampOfChannel[0] = -1
        let mixer = try await FakeXAirMixer(state)
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)

        await #expect(throws: MixerLinkProblem.noPreamp(channel: 1)) { try await driver.applyMixHold(channel: 1, gainChangeDb: 6) }
        #expect(mixer.writes.isEmpty)
    }

    @Test("Gain stops at the preamp's +60 dB; the compensation follows the gain actually set")
    func gainClampedAtTop() async throws {
        var state = Self.kickDesk()
        state.headampGains[0] = Float(X32Values.headampGain.toFloat(57))   // +57 dB
        let mixer = try await FakeXAirMixer(state)
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)

        let result = try await driver.applyMixHold(channel: 1, gainChangeDb: 6)

        #expect(result.toGainDb == 60)
        #expect(result.held[MixHold.Setting(channel: 1, parameter: .gateThreshold)] == -34, "-37 + 3, not + 6")
    }

    /// Replays the writes in order and returns the loudest the channel got in the mix along the way, against where it
    /// started: gain + fader, and gain + each pre-fader send, in dB. Mix Hold must never make it louder, even for a
    /// moment, so this is at most a hair above 0.
    static func loudestRise(_ writes: [(address: String, value: OSCArgument)], start: [String: Double]) -> Double {
        var now = start
        func level(_ to: String) -> Double { (now["/headamp/000/gain"] ?? 0) + (now[to] ?? 0) }
        let paths = ["/ch/01/mix/fader", "/ch/01/mix/01/level", "/ch/01/mix/02/level"]
        let base = paths.map { level($0) }
        var worst = -Double.infinity
        for write in writes {
            guard case .float(let f) = write.value else { continue }
            switch write.address {
            case "/headamp/000/gain": now[write.address] = X32Values.headampGain.toDb(Double(f))
            case "/ch/01/mix/fader": now[write.address] = X32Values.fader.toDb(Double(f))
            case let a where a.hasPrefix("/ch/01/mix/") && a.hasSuffix("/level"): now[a] = X32Values.level.toDb(Double(f))
            default: continue
            }
            worst = max(worst, zip(paths, base).map { level($0) - $1 }.max()!)
        }
        return worst
    }

    static let kickStart = ["/headamp/000/gain": -12.0, "/ch/01/mix/fader": X32Values.fader.toDb(0.6461),
                            "/ch/01/mix/01/level": -20.0, "/ch/01/mix/02/level": -8.75]

    /// Waits until the fake has received `count` writes (sends are fire-and-forget).
    static func writes(of mixer: FakeXAirMixer, atLeast count: Int) async throws -> [(address: String, value: OSCArgument)] {
        for _ in 0..<200 where mixer.writes.count < count { try await Task.sleep(for: .milliseconds(10)) }
        return mixer.writes
    }

    @Test("Raising the gain by 25 dB ramps in steps of at most 3 dB, and the channel never gets louder in the mix")
    func raiseRampsWithoutGettingLouder() async throws {
        let mixer = try await FakeXAirMixer(Self.kickDesk())
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)

        let step = try await driver.applyMixHold(channel: 1, gainChangeDb: 25)

        let writes = mixer.writes
        let gainWrites = writes.filter { $0.address == "/headamp/000/gain" }
        #expect(gainWrites.count == 9, "3 dB a step (Eric, #688)")
        #expect(Self.loudestRise(writes, start: Self.kickStart) <= 0.3, "never louder than at the start")
        #expect(step.toGainDb == 13)
        #expect(try await driver.gainDb(ofHeadamp: 0) == 13, "ends exactly where planned")
    }

    @Test("Lowering the gain ramps too, and never gets louder")
    func lowerRampsWithoutGettingLouder() async throws {
        var state = Self.kickDesk()
        state.headampGains[0] = Float(X32Values.headampGain.toFloat(10))
        let mixer = try await FakeXAirMixer(state)
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)
        var start = Self.kickStart
        start["/headamp/000/gain"] = 10

        _ = try await driver.applyMixHold(channel: 1, gainChangeDb: -6)

        #expect(Self.loudestRise(mixer.writes, start: start) <= 0.3)
    }

    @Test("Undo ramps back the same way and ends on the exact values from before")
    func undoRampsBack() async throws {
        let mixer = try await FakeXAirMixer(Self.kickDesk())
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)
        let before = try await driver.mixHoldState(ofChannel: 1)
        let step = try await driver.applyMixHold(channel: 1, gainChangeDb: 25)
        let applied = mixer.writes.count
        var start = Self.kickStart
        start["/headamp/000/gain"] = 13
        start["/ch/01/mix/fader"] = (start["/ch/01/mix/fader"] ?? 0) - 25
        start["/ch/01/mix/01/level"] = -45
        start["/ch/01/mix/02/level"] = -33.75

        try await driver.undo(step)

        #expect(Self.loudestRise(Array(mixer.writes.dropFirst(applied)), start: start) <= 0.6)
        #expect(try await driver.mixHoldState(ofChannel: 1) == before)
        #expect(try await driver.gainDb(ofHeadamp: 0) == -12)
    }

    @Test("Two X32 channels on one headamp are one preamp move, and so is a stereo-linked pair (#458)")
    func sharedAndLinkedPreamp() async throws {
        var state = FakeXAirMixer.State.x32()
        state.headampOfChannel[16] = 0   // channel 17 on local input 1, like channel 1
        let mixer = try await FakeXAirMixer(state)
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)

        #expect(try await driver.preamp(ofChannel: 17) == driver.preamp(ofChannel: 1))
        #expect(try await driver.preamp(ofChannel: 4) != driver.preamp(ofChannel: 3))
        mixer.update { $0.set["/config/chlink/3-4"] = .int(1) }
        #expect(try await driver.preamp(ofChannel: 4) != driver.preamp(ofChannel: 3), "linked strips, preamps not linked")
        mixer.update { $0.set["/config/linkcfg/hadly"] = .int(1) }
        #expect(try await driver.preamp(ofChannel: 4) == driver.preamp(ofChannel: 3))
    }

    @Test("Two channels on one headamp: Mix Hold compensates both, so the other channel's level in the mix stays put (#473)")
    func sharedHeadampCompensatesBoth() async throws {
        var state = FakeXAirMixer.State.x32()
        state.headampOfChannel[16] = 0   // channel 17 on local input 1, like channel 1
        state.channels[16].inputSource = 1
        state.channels[4].gateKey = 1    // channel 5's gate keyed from In01, which both channels take
        let mixer = try await FakeXAirMixer(state)
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)

        let step = try await driver.applyMixHold(channel: 1, gainChangeDb: 6)
        #expect(step.changes.filter { $0.setting == MixHold.Setting(channel: 5, parameter: .gateThreshold) }.count == 1)

        let fader17 = try #require(step.changes.first { $0.setting == MixHold.Setting(channel: 17, parameter: .mainFader) })
        #expect(abs(fader17.toDb - (fader17.fromDb - 6)) < 0.05)
        #expect(step.changes.contains { $0.setting == MixHold.Setting(channel: 17, parameter: .gateThreshold) })
        #expect(mixer.writes.contains { $0.address == "/ch/17/mix/fader" })
        #expect(!step.changes.contains { $0.setting.channel == 2 }, "channel 2 is on its own headamp")

        try await driver.undo(step)
        #expect(mixer.writes.last { $0.address == "/ch/17/mix/fader" }?.value == .float(0.75), "Undo puts channel 17 back too")
        #expect(mixer.writes.last { $0.address == "/ch/17/gate/thr" }?.value == .float(0.5), "and its gate threshold")
    }

    @Test("The channel-to-preamp routing is read once, and again after a pushed source change (#874)")
    func routingReadOnceAndAfterAPush() async throws {
        var state = FakeXAirMixer.State.x32()
        state.headampOfChannel[16] = 0   // channel 17 shares local input 1 with channel 1
        let mixer = try await FakeXAirMixer(state)
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)
        _ = try await driver.sources(usbChannelCount: 32)   // as the Link does before live updates
        var changes = driver.sourceChanges().makeAsyncIterator()
        try await driver.renewLiveUpdates()
        _ = try await driver.applyMixHold(channel: 1, gainChangeDb: 3)
        var seen = mixer.queries.count

        let again = try await driver.applyMixHold(channel: 1, gainChangeDb: 3)
        #expect(mixer.queries.dropFirst(seen).filter { $0.hasSuffix("/index") } == ["/-ha/00/index"], "only the channel asked for is read fresh")
        #expect(again.changes.contains { $0.setting == MixHold.Setting(channel: 17, parameter: .mainFader) })

        seen = mixer.queries.count
        mixer.update { $0.headampOfChannel[16] = 16 }   // channel 17 moves to its own preamp
        mixer.setSource(channel: 17, to: 17)
        mixer.rename(channel: 2, to: "Snare")
        _ = await changes.next()   // the rename, after the source change in order
        let moved = try await driver.applyMixHold(channel: 1, gainChangeDb: 3)
        #expect(!moved.changes.contains { $0.setting.channel == 17 })
        #expect(mixer.queries.dropFirst(seen).filter { $0.hasSuffix("/index") }.count == 32, "a source change read the routing again")
    }

    @Test("A gain move the mixer stops answering partway says what it wrote, and Undo puts that back exactly (#450)")
    func interruptedMoveReportsWhatItWrote() async throws {
        var state = FakeXAirMixer.State.x32()
        state.stopsAnsweringAfterWrites = 9   // a few ramp steps into a +12 dB move
        let mixer = try await FakeXAirMixer(state)
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)
        let before = try await driver.mixHoldState(ofChannel: 1)
        let gainBefore = try await driver.gainDb(ofHeadamp: 0)

        let step = try await Self.interruptedMove(on: mixer, gainChangeDb: 12)

        try Self.expectReportsWhatLanded(step, on: mixer, gainBefore: gainBefore)
        #expect(step.fromGainDb == gainBefore)
        #expect(step.toGainDb > gainBefore && step.toGainDb < gainBefore + 12, "partway: what was written, not the plan")
        let fader = try #require(step.changes.first { $0.setting == MixHold.Setting(channel: 1, parameter: .mainFader) })
        #expect(step.held[fader.setting] == fader.toDb)
        try await driver.undo(step)
        #expect(try await driver.mixHoldState(ofChannel: 1) == before)
        #expect(try await driver.gainDb(ofHeadamp: 0) == gainBefore)
    }

    @Test("A raise the mixer stops answering before the gain was written reports no gain move, and Undo puts the compensations back (#481)")
    func interruptedBeforeTheGain() async throws {
        var state = FakeXAirMixer.State.x32()
        state.stopsAnsweringAfterWrites = 1   // the first ramp step's compensations land; its gain never does
        let mixer = try await FakeXAirMixer(state)
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)
        let before = try await driver.mixHoldState(ofChannel: 1)
        let gainBefore = try await driver.gainDb(ofHeadamp: 0)

        let step = try await Self.interruptedMove(on: mixer, gainChangeDb: 6)

        #expect(!mixer.writes.contains { $0.address == "/headamp/000/gain" }, "no gain write landed")
        try Self.expectReportsWhatLanded(step, on: mixer, gainBefore: gainBefore)
        #expect(step.toGainDb == gainBefore)
        #expect(!step.changes.isEmpty)
        try await driver.undo(step)
        #expect(try await driver.mixHoldState(ofChannel: 1) == before)
        #expect(try await driver.gainDb(ofHeadamp: 0) == gainBefore)
    }

    /// Runs a Mix Hold on channel 1 that the fake stops answering partway, and returns the step it reports (#25).
    ///
    /// The move needs the one timeout that must run out, so it gets its own driver with `Loopback.mixedTimeout`: long
    /// enough for a busy runner's answers before the silence, and the silence costs it once. Everything around the move
    /// reads with the generous `Loopback.replyTimeout`. The fake answers again when this returns.
    static func interruptedMove(on mixer: FakeXAirMixer, gainChangeDb: Double) async throws -> GainStep {
        let mover = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.mixedTimeout)
        var interrupted: GainStep?
        do {
            _ = try await mover.applyMixHold(channel: 1, gainChangeDb: gainChangeDb)
        } catch {
            if case .gainMoveInterrupted(let step) = error { interrupted = step }
        }
        mixer.update { $0.answers = true; $0.stopsAnsweringAfterWrites = nil }
        // Answered on the move's own connection: once it's back, the fake has taken every write sent before it.
        _ = try await mover.identify()
        return try #require(interrupted)
    }

    /// The step reports exactly what landed on the fake: the last value written to each address, the gain included.
    static func expectReportsWhatLanded(_ step: GainStep, on mixer: FakeXAirMixer, gainBefore: Double) throws {
        var landed: [String: Float] = [:]
        for write in mixer.writes {
            guard case .float(let value) = write.value else { continue }
            landed[write.address] = value
        }
        let gainAddress = X32Driver.gainAddress(step.headamp)
        #expect(step.toGainDb == landed[gainAddress].map { X32Driver.gainScale(step.headamp).db(ofOSC: $0) } ?? gainBefore)
        var reported: [String: MixHold.Change] = [:]
        for change in step.changes {
            let address = X32Driver.address(of: change.setting)
            #expect(reported[address] == nil, "\(address) reported once")
            reported[address] = change
        }
        #expect(Set(reported.keys) == Set(landed.keys).subtracting([gainAddress]), "every setting written is reported, and only those")
        for (address, change) in reported {
            let value = try #require(landed[address])
            #expect(change.toDb == X32Driver.scale(of: change.setting.parameter).db(ofOSC: value), "\(address)")
        }
    }

    @Test("An X32 preamp-linked pair: Mix Hold asked on channel 4 compensates channel 3's strip too (#393)")
    func linkedPartnerCompensated() async throws {
        var state = FakeXAirMixer.State.x32()
        state.set["/config/chlink/3-4"] = .int(1)
        state.set["/config/linkcfg/hadly"] = .int(1)
        let mixer = try await FakeXAirMixer(state)
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)

        let step = try await driver.applyMixHold(channel: 4, gainChangeDb: 6)

        #expect(step.changes.contains { $0.setting == MixHold.Setting(channel: 3, parameter: .mainFader) })
        #expect(step.changes.contains { $0.setting == MixHold.Setting(channel: 4, parameter: .mainFader) })
        #expect(!step.changes.contains { $0.setting.channel == 5 })
    }
    @Test("Reads what each gate and compressor listens to: its own input, its linked partner's, or another source (#497)")
    func readsKeys() async throws {
        var state = Self.kickDesk()                  // channel 2's compressor keyed from In01: channel 1's input
        state.channels[4].gateKey = 5                // channel 5's gate keyed from In05: its own input
        state.channels[3].compressorKey = 3          // channel 4's compressor keyed from In03: its linked partner's
        state.set["/config/chlink/3-4"] = .int(1)
        state.set["/config/linkcfg/hadly"] = .int(1)
        let mixer = try await FakeXAirMixer(state)
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)

        #expect(try await driver.mixHoldState(ofChannel: 1).gateKey == .own)
        #expect(try await driver.mixHoldState(ofChannel: 2).compressorKey == .source(1))
        #expect(try await driver.mixHoldState(ofChannel: 2).source == 2)
        #expect(try await driver.mixHoldState(ofChannel: 5).gateKey == .own)
        #expect(try await driver.mixHoldState(ofChannel: 4).compressorKey == .source(3))
    }
    @Test("Two channels on one headamp through different inputs: a gate keyed from the other's input still moves (#497 review)")
    func keyedFromSharedHeadampInput() async throws {
        var state = Self.kickDesk()
        state.set["/-ha/08/index"] = .int(0)          // channel 9 (In09) is on headamp 0 too, as channel 1 (In01)
        state.channels[8].gateKey = 1                 // channel 9's gate keyed from In01
        state.channels[8].gateThreshold = 0.5         // -40 dB
        let mixer = try await FakeXAirMixer(state)
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)

        let step = try await driver.applyMixHold(channel: 1, gainChangeDb: 6)

        #expect(step.changes.filter { $0.setting == MixHold.Setting(channel: 9, parameter: .gateThreshold) }.count == 1)
    }

    @Test("A gate at 0 dB and a compressor at -3 dB, both off: +6 dB moves only the preamp, with no end stop (#685)")
    func dynamicsOffLeftAlone() async throws {
        var state = Self.kickDesk()
        state.channels[0].gateOn = 0
        state.channels[0].compressorOn = 0
        state.channels[0].gateThreshold = 1         // 0 dB
        state.channels[0].compressorThreshold = 0.95   // -3 dB: on, +6 would stop at +3
        let mixer = try await FakeXAirMixer(state)
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)

        let step = try await driver.applyMixHold(channel: 1, gainChangeDb: 6)

        #expect(step.limitedBy == nil)
        #expect(step.toGainDb == -6)
        #expect(!step.changes.contains { $0.setting.channel == 1 && !$0.setting.parameter.isLevel })
        #expect(!mixer.writes.contains { $0.address.hasPrefix("/ch/01/") && $0.address.hasSuffix("/thr") })
    }

    @Test("A compressor that's off on channel 2, keyed from channel 1 and at -3 dB: +6 dB on channel 1 leaves it alone (#685)")
    func keyedDynamicsOffLeftAlone() async throws {
        var state = Self.kickDesk()                 // channel 2's compressor keyed from channel 1
        state.channels[1].compressorOn = 0
        state.channels[1].compressorThreshold = 0.95   // -3 dB: on, +6 would stop at +3
        let mixer = try await FakeXAirMixer(state)
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)

        let step = try await driver.applyMixHold(channel: 1, gainChangeDb: 6)

        #expect(step.limitedBy == nil)
        #expect(!step.changes.contains { $0.setting == MixHold.Setting(channel: 2, parameter: .compressorThreshold) })
        #expect(!mixer.writes.contains { $0.address == "/ch/02/dyn/thr" })
    }

    @Test("A gate that's on at 0 dB still stops a boost at its end stop (#685)")
    func dynamicsOnStillStops() async throws {
        var state = Self.kickDesk()
        state.channels[0].gateThreshold = 1         // 0 dB
        let mixer = try await FakeXAirMixer(state)
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)

        let step = try await driver.applyMixHold(channel: 1, gainChangeDb: 6)

        #expect(step.limitedBy == MixHold.Limit(setting: MixHold.Setting(channel: 1, parameter: .gateThreshold), endDb: 0))
    }

    @Test("A compressor that's on at the top of its range (0 dB) never acts: a -6 dB cut doesn't lower it (#685)")
    func compressorAtTopLeftAlone() async throws {
        var state = Self.kickDesk()
        state.channels[0].compressorThreshold = 1   // 0 dB, the top of -60...0
        let mixer = try await FakeXAirMixer(state)
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)

        let step = try await driver.applyMixHold(channel: 1, gainChangeDb: -6)

        #expect(step.limitedBy == nil)
        #expect(!step.changes.contains { $0.setting == MixHold.Setting(channel: 1, parameter: .compressorThreshold) })
        #expect(!mixer.writes.contains { $0.address == "/ch/01/dyn/thr" })
    }

    @Test("A gate that's on at the bottom of its range (-80 dB) is always open: a +6 dB boost doesn't raise it (#685)")
    func gateAtBottomLeftAlone() async throws {
        var state = Self.kickDesk()
        state.channels[0].gateThreshold = 0         // -80 dB, the bottom of -80...0
        let mixer = try await FakeXAirMixer(state)
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)

        let step = try await driver.applyMixHold(channel: 1, gainChangeDb: 6)

        #expect(step.limitedBy == nil)
        #expect(!step.changes.contains { $0.setting == MixHold.Setting(channel: 1, parameter: .gateThreshold) })
        #expect(!mixer.writes.contains { $0.address == "/ch/01/gate/thr" })
    }

    @Test("A gate that's off on channel 3, keyed from channel 1 and at -3 dB: +6 dB on channel 1 leaves it alone (#685)")
    func keyedGateOffLeftAlone() async throws {
        var state = Self.kickDesk()
        state.channels[2].gateKey = 1               // channel 3's gate keyed from channel 1 (In01 on the X32)
        state.channels[2].gateOn = 0
        state.channels[2].gateThreshold = 0.9625    // -3 dB: on, +6 would stop at +3
        let mixer = try await FakeXAirMixer(state)
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)

        let step = try await driver.applyMixHold(channel: 1, gainChangeDb: 6)

        #expect(step.limitedBy == nil)
        #expect(!step.changes.contains { $0.setting == MixHold.Setting(channel: 3, parameter: .gateThreshold) })
        #expect(!mixer.writes.contains { $0.address == "/ch/03/gate/thr" })
    }

    @Test("Keyed dynamics that are on but do nothing (a compressor at 0 dB, a gate at -80 dB) are left alone, with no end stop (#685)")
    func keyedDynamicsIdleLeftAlone() async throws {
        var state = Self.kickDesk()                 // channel 2's compressor keyed from channel 1
        state.channels[1].compressorThreshold = 1   // 0 dB, the top of -60...0
        state.channels[2].gateKey = 1               // channel 3's gate keyed from channel 1 (In01 on the X32)
        state.channels[2].gateThreshold = 0         // -80 dB, the bottom of -80...0
        let mixer = try await FakeXAirMixer(state)
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)

        let boost = try await driver.applyMixHold(channel: 1, gainChangeDb: 6)
        let cut = try await driver.applyMixHold(channel: 1, gainChangeDb: -12)

        #expect(boost.limitedBy == nil && cut.limitedBy == nil)
        #expect(!(boost.changes + cut.changes).contains { $0.setting.channel != 1 })
        #expect(!mixer.writes.contains { $0.address == "/ch/02/dyn/thr" || $0.address == "/ch/03/gate/thr" })
    }

    @Test("A compressor on at -3 dB: +6 dB stops at +3 with its end stop, and the next step, given what auto-gain moved, stays stopped (#685)")
    func movedToEdgeStillStops() async throws {
        var state = Self.kickDesk()
        state.channels[0].compressorThreshold = 0.95   // -3 dB
        let mixer = try await FakeXAirMixer(state)
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)
        let compressor = MixHold.Limit(setting: MixHold.Setting(channel: 1, parameter: .compressorThreshold), endDb: 0)

        let first = try await driver.applyMixHold(channel: 1, gainChangeDb: 6)
        let second = try await driver.applyMixHold(channel: 1, gainChangeDb: 3, live: Set(first.changes.map(\.setting)))

        #expect(first.toGainDb - first.fromGainDb == 3 && first.limitedBy == compressor)
        #expect(second.toGainDb == second.fromGainDb && second.limitedBy == compressor)
    }

    @Test("A cut the fader near its +10 dB top can only partly make up moves the X32 preamp in whole 0.5 dB steps, no further than the fader can follow (#1153)")
    func limitedCutStaysOnPreampSteps() async throws {
        var state = Self.kickDesk()
        state.headampGains[0] = Float(X32Values.headampGain.toFloat(20))   // +20 dB
        state.channels[0].fader = X32Values.fader.oscFloat(8.7)             // a fader step at about +8.71: room for 1.29 dB
        let mixer = try await FakeXAirMixer(state)
        let driver = X32Driver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: Loopback.replyTimeout)
        let faderBefore = try #require(try await driver.mixHoldState(ofChannel: 1).mainFaderDb)

        let step = try await driver.applyMixHold(channel: 1, gainChangeDb: -6)

        #expect(step.limitedBy == MixHold.Limit(setting: MixHold.Setting(channel: 1, parameter: .mainFader), endDb: 10))
        #expect(abs(step.toGainDb - step.fromGainDb - -1) < 1e-9, "1.29 dB of room: two whole half-dB steps")
        let gainAfter = try await driver.gainDb(ofHeadamp: 0)
        let faderAfter = try #require(try await driver.mixHoldState(ofChannel: 1).mainFaderDb)
        #expect(abs(gainAfter - 19) < 1e-9)
        #expect(abs((gainAfter - 20) + (faderAfter - faderBefore)) <= 0.05, "the mix moves no more than half a fader step")
    }
}
#endif
