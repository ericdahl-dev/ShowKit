import MixerLink
import Testing

/// The in-memory Mixer the Input Switch module is tested with (#27): it takes writes by the same rules as the X-Air
/// and X32 drivers, with no socket and no timeout. Its rules were copied from the drivers by reading them; nothing
/// here was compared with a real Mixer.
@Suite("In-memory Mixer: an X-Air")
struct InMemoryXAirTests {
    @Test("It answers as an X-Air and reads channels 1-16 and the aux return, all on their preamps to start with")
    func reads() async throws {
        let mixer = InMemoryMixer.xAir()
        #expect(try await mixer.capabilities() == .xAir)
        let read = try await mixer.usbReturns()
        #expect(read == InputSwitchCapabilities.xAir.allInputs(onUSB: false))
        #expect(read.inputBlocks == nil)
        #expect(await mixer.queries == 2)
    }

    @Test("A write changes exactly the inputs it lists, and is logged")
    func writes() async throws {
        let mixer = InMemoryMixer.xAir()
        let change = USBReturnRouting(channels: [2: true, 16: true], auxReturn: true)
        await mixer.setUSBReturns(change)
        var expected = InputSwitchCapabilities.xAir.allInputs(onUSB: false)
        expected.channels[2] = true
        expected.channels[16] = true
        expected.auxReturn = true
        #expect(try await mixer.usbReturns() == expected)
        #expect(await mixer.writes == [.sources(change)])
    }

    @Test("Like the X-Air driver, it takes no routing that carries X32 blocks, and no input past 16")
    func ignoresOtherMixersWrites() async throws {
        let mixer = InMemoryMixer.xAir()
        await mixer.setUSBReturns(USBReturnRouting(channels: [1: true], inputBlocks: X32InputBlocks(table: .record, banks: [0: 16])))
        await mixer.setUSBReturns(USBReturnRouting(channels: [17: true, 32: true]))
        #expect(try await mixer.usbReturns() == InputSwitchCapabilities.xAir.allInputs(onUSB: false))
        #expect(await mixer.writes.count == 2, "both were sent, neither changed anything")
    }

    @Test("USB trims are read and set, only the ones a write lists")
    func trims() async throws {
        let mixer = InMemoryMixer.xAir(trims: USBReturnTrims(channels: [1: -6, 2: 3], auxReturn: -18))
        await mixer.setUSBTrims(USBReturnTrims(channels: [1: 0]))
        let trims = try await mixer.usbTrims()
        #expect(trims.channels[1] == 0 && trims.channels[2] == 3 && trims.channels[3] == 0 && trims.auxReturn == -18)
        #expect(trims.channels.count == 16)
        #expect(await mixer.writes == [.trims(USBReturnTrims(channels: [1: 0]))])
    }

    @Test("An aux return that doesn't answer is read as nothing, and takes no write")
    func noAuxAnswer() async throws {
        let mixer = InMemoryMixer.xAir(answersAuxReturn: false)
        await mixer.setUSBReturns(USBReturnRouting(auxReturn: true))
        #expect(try await mixer.usbReturns().auxReturn == nil)
        #expect(try await mixer.usbTrims().auxReturn == nil)
    }
}

@Suite("In-memory Mixer: an X32 or M32")
struct InMemoryX32Tests {
    @Test("It answers as an X32 and reads the four blocks of its IN table, every input on its own preamp to start with")
    func reads() async throws {
        let mixer = InMemoryMixer.x32()
        #expect(try await mixer.capabilities() == .x32)
        let read = try await mixer.usbReturns()
        #expect(read.inputBlocks == X32InputBlocks(table: .record, banks: [0: 0, 1: 1, 2: 2, 3: 3]))
        #expect(read.channels == InputSwitchCapabilities.x32.allInputs(onUSB: false).channels)
        #expect(read.auxReturn == nil)
    }

    @Test("A block on its card bank reads as its 8 inputs on USB")
    func cardBlocks() async throws {
        let read = try await InMemoryMixer.x32(banks: [16, 1, 2, 19]).usbReturns()
        #expect(read.channels[1] == true && read.channels[8] == true && read.channels[9] == false && read.channels[32] == true)
    }

    @Test("Like the X32 driver, it writes exactly the blocks listed, to the table named, and takes no write without blocks")
    func writes() async {
        let mixer = InMemoryMixer.x32(banks: [4, 5, 2, 3])
        await mixer.setUSBReturns(USBReturnRouting(channels: [1: true, 2: true]))
        #expect(await mixer.banks(.record) == [4, 5, 2, 3], "an X-Air's write changes nothing")
        await mixer.setUSBReturns(USBReturnRouting(inputBlocks: X32InputBlocks(table: .record, banks: [1: 17])))
        #expect(await mixer.banks(.record) == [4, 17, 2, 3])
        #expect(await mixer.banks(.play) == [0, 1, 2, 3], "the other table is never written")
        await mixer.setUSBReturns(USBReturnRouting(inputBlocks: X32InputBlocks(table: .play, banks: [0: 16, 4: 16, 2: 24])))
        #expect(await mixer.banks(.play) == [16, 1, 2, 3], "no block 4, and no bank 24")
        #expect(await mixer.banks(.record) == [4, 17, 2, 3])
    }

    @Test("A desk on PLAY reads its PLAY table, and goes back to the IN table when the switch is moved")
    func onPlay() async throws {
        let mixer = InMemoryMixer.x32(banks: [16, 1, 2, 3], table: .play)
        #expect(try await mixer.usbReturns().inputBlocks == X32InputBlocks(table: .play, banks: [0: 16, 1: 1, 2: 2, 3: 3]))
        #expect(await mixer.banks(.record) == [0, 1, 2, 3])
        await mixer.moveRecordPlaySwitch(to: .record)
        #expect(try await mixer.usbReturns().inputBlocks?.table == .record)
    }

    @Test("It has no USB trims: a read throws, as the driver's does, and a write changes nothing")
    func noTrims() async {
        let mixer = InMemoryMixer.x32()
        await #expect(throws: InputSwitchProblem.other("This Mixer's USB trims can't be set from here")) { try await mixer.usbTrims() }
        await mixer.setUSBTrims(USBReturnTrims(channels: [1: 0]))
        #expect(await mixer.trimQueries == 1)
    }
}

@Suite("In-memory Mixer: what can go wrong on the way to a Mixer")
struct InMemoryMixerFaultTests {
    @Test("A Mixer that stopped answering throws what happened on every read, and still takes writes it can't confirm")
    func stopsAnswering() async {
        let mixer = InMemoryMixer.xAir()
        await mixer.stopAnswering(.localNetworkDenied)
        await #expect(throws: InputSwitchProblem.localNetworkDenied) { try await mixer.capabilities() }
        await #expect(throws: InputSwitchProblem.localNetworkDenied) { try await mixer.usbReturns() }
        await #expect(throws: InputSwitchProblem.localNetworkDenied) { try await mixer.usbTrims() }
        await mixer.answerAgain()
        #expect(await (try? mixer.usbReturns()) != nil)
    }

    @Test("A Mixer set to stop after one write takes that write, then answers nothing")
    func stopsAfterWrites() async {
        let mixer = InMemoryMixer.xAir()
        await mixer.stopAnswering(afterWrites: 1)
        #expect(await (try? mixer.usbReturns()) != nil)
        await mixer.setUSBReturns(USBReturnRouting(channels: [1: true]))
        await #expect(throws: InputSwitchProblem.noReply) { try await mixer.usbReturns() }
        await mixer.answerAgain()
        #expect(await (try? mixer.usbReturns())?.channels[1] == true, "the write had arrived")
    }

    @Test("Lost writes change nothing; lost blocks lose only those blocks")
    func lostWrites() async throws {
        let xAir = InMemoryMixer.xAir()
        await xAir.loseWrites()
        await xAir.setUSBReturns(USBReturnRouting(channels: [1: true]))
        await xAir.setUSBTrims(USBReturnTrims(channels: [1: 6]))
        #expect(try await xAir.usbReturns().channels[1] == false)
        #expect(try await xAir.usbTrims().channels[1] == 0)

        let x32 = InMemoryMixer.x32()
        await x32.loseWrites(ofBlocks: [1])
        await x32.setUSBReturns(USBReturnRouting(inputBlocks: X32InputBlocks(table: .record, banks: [0: 16, 1: 17])))
        #expect(await x32.banks(.record) == [16, 1, 2, 3])
    }

    @Test("A Mixer slow to apply a write shows it only after the reads it lags by")
    func slow() async throws {
        let mixer = InMemoryMixer.xAir()
        await mixer.lag(reads: 1)
        await mixer.setUSBReturns(USBReturnRouting(channels: [1: true]))
        #expect(try await mixer.usbReturns().channels[1] == false)
        #expect(try await mixer.usbReturns().channels[1] == true)
    }
}
