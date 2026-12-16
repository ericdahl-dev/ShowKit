import Foundation
import Testing

@testable import MixerLink

private let onPreamps = InputSwitchCapabilities.xAir.allInputs(onUSB: false)
private let oneToFour = USBReturnRouting(channels: [1: true, 2: true, 3: true, 4: true])
private let oneToSixteen = Dictionary(uniqueKeysWithValues: (1...16).map { ($0, true) })

/// A Mixer the app "crashes" on at the first write: it notes what a new Input Switch, started from the same store at
/// that moment, would offer to restore, and the write never arrives.
private actor CrashOnWrite: InputSwitchMixer {
    let store: InMemoryInputSwitchStore
    var offeredAtNextLaunch: InputSwitchRecord?
    init(store: InMemoryInputSwitchStore) { self.store = store }

    func capabilities() async throws(InputSwitchProblem) -> InputSwitchCapabilities { .xAir }
    func usbReturns() async throws(InputSwitchProblem) -> USBReturnRouting { onPreamps }
    func usbTrims() async throws(InputSwitchProblem) -> USBReturnTrims { USBReturnTrims() }
    func setUSBTrims(_ trims: USBReturnTrims) async {}
    func setUSBReturns(_ routing: USBReturnRouting) async {
        let store = store
        offeredAtNextLaunch = await MainActor.run {
            InputSwitch(host: "fake", store: store, pause: .zero) { _ in InMemoryMixer.xAir() }.pending
        }
    }
}

@MainActor
@Suite("Input Switch on an X-Air: plan, switch, confirm, Restore, with the record stored first (#27)")
struct InputSwitchXAirTests {
    let store = InMemoryInputSwitchStore()

    func inputSwitch(_ mixer: any InputSwitchMixer, host: String? = "fake") -> InputSwitch {
        InputSwitch(host: host, store: store, pause: .zero) { _ in mixer }
    }

    /// Plans a switch for `usbChannels` and makes it, as an app does once the operator agrees.
    func switchFor(_ usbChannels: Set<Int>, in inputs: InputSwitch) async {
        guard case .switchNeeded(let record) = await inputs.plan(usbChannels: usbChannels) else {
            Issue.record("expected a switch for \(usbChannels.sorted())")
            return
        }
        #expect(await inputs.apply(record) == .confirmed)
    }

    @Test("With no Mixer address, plan says not set up and asks the Mixer nothing")
    func notSetUp() async {
        let mixer = InMemoryMixer.xAir()
        #expect(await inputSwitch(mixer, host: nil).plan(usbChannels: [1, 2]) == .notSetUp)
        #expect(await mixer.queries == 0)
    }

    @Test("A Mixer that can't be read plans as unreachable, with what happened and no wording (#41)")
    func planUnreachable() async {
        let mixer = InMemoryMixer.xAir()
        await mixer.stopAnswering()
        #expect(await inputSwitch(mixer).plan(usbChannels: [1]) == .unreachable(.noReply))
        await mixer.stopAnswering(.localNetworkDenied)
        #expect(await inputSwitch(mixer).plan(usbChannels: [1]) == .unreachable(.localNetworkDenied))
    }

    @Test("Inputs already on USB need nothing switched")
    func planNothing() async {
        #expect(await inputSwitch(InMemoryMixer.xAir(sources: oneToFour)).plan(usbChannels: [1, 2]) == .nothingToSwitch)
    }

    @Test("Inputs on their preamps plan a switch: the record of what was read and what changes, and nothing is written yet")
    func planSwitch() async {
        let mixer = InMemoryMixer.xAir()
        #expect(await inputSwitch(mixer).plan(usbChannels: [1, 2, 3, 4])
                == .switchNeeded(InputSwitchRecord(host: "fake", read: onPreamps, change: oneToFour)))
        #expect(await mixer.writes.isEmpty)
        #expect(store.stored == nil)
    }

    @Test("A crash between the save and the write: the record was stored first, so the next launch still offers the Restore")
    func storedBeforeWrite() async {
        let record = InputSwitchRecord(host: "fake", read: onPreamps, change: oneToFour)
        let mixer = CrashOnWrite(store: store)
        _ = await inputSwitch(mixer).apply(record)
        let offered = await mixer.offeredAtNextLaunch
        #expect(offered?.change == record.change && offered?.read == record.read && offered?.host == "fake")
        #expect(offered?.unconfirmed == oneToFour, "stored with none of the switch confirmed yet")
        #expect(offered?.confirmedUSBChannels == [], "so after the crash nothing is said to be on USB")
    }

    // MARK: What the Mixer confirmed (SoundcheckPlayer #124, #136)

    @Test("A confirmed switch names its USB Channels, the aux return as 17-18, here and at the next launch")
    func confirmedChannels() async {
        let mixer = InMemoryMixer.xAir()
        let first = inputSwitch(mixer)
        await switchFor([1, 2, 17, 18], in: first)
        #expect(first.pending?.confirmedUSBChannels == [1, 2, 17, 18])
        #expect(first.pending?.hasUnconfirmedUSB == false)
        #expect(inputSwitch(mixer).pending?.confirmedUSBChannels == [1, 2, 17, 18])
    }

    @Test("A switch whose writes are lost claims nothing on USB, here and at the next launch, and is still there to restore")
    func lostSwitchClaimsNothing() async {
        let mixer = InMemoryMixer.xAir()
        await mixer.loseWrites()
        let first = inputSwitch(mixer)
        _ = await first.apply(InputSwitchRecord(host: "fake", read: onPreamps, change: oneToFour))
        #expect(first.pending?.confirmedUSBChannels == [])
        #expect(first.pending?.hasUnconfirmedUSB == true)
        #expect(first.pending?.change == oneToFour)
        #expect(inputSwitch(mixer).pending?.confirmedUSBChannels == [])
    }

    @Test("A switch only part of which reads back names that part")
    func partlyConfirmed() async {
        let mixer = InMemoryMixer.xAir()
        let first = inputSwitch(mixer)
        // Channel 20 is no input of an X-Air: its write changes nothing, so it never reads back.
        let change = USBReturnRouting(channels: [1: true, 2: true, 20: true])
        guard case .notConfirmed = await first.apply(InputSwitchRecord(host: "fake", read: onPreamps, change: change)) else {
            Issue.record("channel 20 can't read back")
            return
        }
        #expect(first.pending?.confirmedUSBChannels == [1, 2])
        #expect(first.pending?.unconfirmed == USBReturnRouting(channels: [20: true]))
        #expect(inputSwitch(mixer).pending?.confirmedUSBChannels == [1, 2], "stored again after the read-back")
    }

    @Test("A Mixer that stops answering during the switch confirms nothing")
    func silentSwitchConfirmsNothing() async {
        let mixer = InMemoryMixer.xAir()
        await mixer.stopAnswering(afterWrites: 1)
        let first = inputSwitch(mixer)
        _ = await first.apply(InputSwitchRecord(host: "fake", read: onPreamps, change: oneToFour))
        #expect(first.pending?.confirmedUSBChannels == [])
        #expect(first.pending?.hasUnconfirmedUSB == true)
    }

    @Test("A second switch the Mixer confirms names only its own channels; the first, never confirmed, stays out")
    func secondConfirmedFirstNot() async {
        let mixer = InMemoryMixer.xAir()
        let first = inputSwitch(mixer)
        await mixer.loseWrites()
        _ = await first.apply(InputSwitchRecord(host: "fake", read: onPreamps, change: oneToFour))
        await mixer.answerAgain()
        #expect(await first.apply(InputSwitchRecord(host: "fake", read: onPreamps, change: USBReturnRouting(channels: [5: true, 6: true]))) == .confirmed)
        #expect(first.pending?.confirmedUSBChannels == [5, 6])
        #expect(first.pending?.hasUnconfirmedUSB == true)
    }

    @Test("Switching again the inputs that didn't confirm, and confirming them, names them")
    func confirmedOnSecondTry() async {
        let mixer = InMemoryMixer.xAir()
        let first = inputSwitch(mixer)
        await mixer.loseWrites()
        _ = await first.apply(InputSwitchRecord(host: "fake", read: onPreamps, change: oneToFour))
        await mixer.answerAgain()
        #expect(await first.apply(InputSwitchRecord(host: "fake", read: onPreamps, change: oneToFour)) == .confirmed)
        #expect(first.pending?.confirmedUSBChannels == [1, 2, 3, 4])
        #expect(first.pending?.hasUnconfirmedUSB == false)
    }

    @Test("A record stored by today's SoundcheckPlayer before its write is offered claiming nothing, and its Restore still puts everything back")
    func unconfirmedRecordRestores() async throws {
        let mixer = InMemoryMixer.xAir(sources: USBReturnRouting(channels: [1: true, 2: true, 3: true, 4: true], auxReturn: true))
        store.stored = StoredSinceConfirmed.xAirBeforeWrite
        let inputs = inputSwitch(mixer)
        #expect(inputs.pending?.confirmedUSBChannels == [])
        #expect(await inputs.restore() == .confirmed)
        #expect(try await mixer.usbReturns() == onPreamps)
    }

    @Test("A switch that reaches the Mixer is confirmed, and stays pending until it is restored, here and at the next launch")
    func applyConfirmed() async throws {
        let mixer = InMemoryMixer.xAir()
        let record = InputSwitchRecord(host: "fake", read: onPreamps, change: oneToFour)
        let first = inputSwitch(mixer)
        #expect(await first.apply(record) == .confirmed)
        #expect(try await mixer.usbReturns().channels[3] == true)
        #expect(first.pending == record)
        #expect(inputSwitch(mixer).pending == record)
        #expect(store.stored == record.stored())
    }

    @Test("A switch whose writes are lost is not confirmed, and says which inputs")
    func applyLost() async {
        let mixer = InMemoryMixer.xAir()
        await mixer.loseWrites()
        let inputs = inputSwitch(mixer)
        #expect(await inputs.apply(InputSwitchRecord(host: "fake", read: onPreamps, change: oneToFour)) == .notConfirmed(oneToFour))
        #expect(inputs.pending != nil, "the Restore is still offered")
    }

    @Test("An aux return whose write is lost is unconfirmed, so USB Channels 17-18 are never named as on USB, here or at the next launch")
    func applyLostAuxReturn() async {
        let mixer = InMemoryMixer.xAir()
        await mixer.loseWrites()
        let inputs = inputSwitch(mixer)
        let auxReturn = USBReturnRouting(auxReturn: true)
        #expect(await inputs.apply(InputSwitchRecord(host: "fake", read: onPreamps, change: auxReturn)) == .notConfirmed(auxReturn))
        #expect(inputs.pending?.confirmedUSBChannels == [])
        #expect(inputs.pending?.hasUnconfirmedUSB == true)
        #expect(inputSwitch(mixer).pending?.confirmedUSBChannels == [])
    }

    @Test("A Mixer slow to apply a write is confirmed on a later read")
    func applySlow() async {
        let mixer = InMemoryMixer.xAir()
        await mixer.lag(reads: 1)
        #expect(await inputSwitch(mixer).apply(InputSwitchRecord(host: "fake", read: onPreamps, change: oneToFour)) == .confirmed)
    }

    @Test("A Mixer that stops answering mid-switch: the write went out, nothing is known, and the Restore stays offered")
    func stopsMidSwitch() async throws {
        let mixer = InMemoryMixer.xAir()
        await mixer.stopAnswering(afterWrites: 1)
        let inputs = inputSwitch(mixer)
        guard case .switchNeeded(let record) = await inputs.plan(usbChannels: [1, 2, 3, 4]) else {
            Issue.record("the Mixer answers until its first write")
            return
        }
        #expect(await inputs.apply(record) == .unreachable(.noReply))
        #expect(inputs.pending?.change == record.change && inputs.pending?.read == record.read)
        #expect(inputs.pending?.unconfirmed == oneToFour, "nothing is known, so nothing is confirmed")
        #expect(store.stored == inputs.pending?.stored())
        #expect(await mixer.writes == [.sources(oneToFour)])

        #expect(await inputs.restore() == .unreachable(.noReply))
        #expect(inputs.pending?.change == record.change)
        await mixer.answerAgain()
        #expect(await inputs.restore() == .confirmed)
        #expect(try await mixer.usbReturns() == onPreamps)
    }

    @Test("A Restore puts back exactly what was read, is confirmed, and clears the record")
    func restoreConfirmed() async throws {
        var read = onPreamps
        read.channels[2] = true  // on USB already, before the switch
        let mixer = InMemoryMixer.xAir(sources: read)
        let first = inputSwitch(mixer)
        await switchFor([1, 2, 3], in: first)
        #expect(await first.restore() == .confirmed)
        #expect(try await mixer.usbReturns() == read)
        #expect(first.pending == nil && first.restoreProblem == nil && store.stored == nil)
        #expect(inputSwitch(mixer).pending == nil)
        #expect(await first.restore() == nil, "nothing is pending")
    }

    @Test("Off the Mixer's network, a Restore is unreachable, never confirmed, and keeps the record with the reason")
    func restoreUnreachable() async {
        let mixer = InMemoryMixer.xAir()
        let first = inputSwitch(mixer)
        let record = InputSwitchRecord(host: "fake", read: onPreamps, change: oneToFour)
        _ = await first.apply(record)
        await mixer.loseWrites()
        await mixer.stopAnswering(.networkUnreachable)
        #expect(await first.restore() == .unreachable(.networkUnreachable))
        #expect(first.pending == record && first.restoreProblem == .unreachable(.networkUnreachable))
        #expect(inputSwitch(mixer).pending == record)
    }

    @Test("A Restore whose writes are lost keeps the record and names the inputs still on USB")
    func restoreNotConfirmed() async {
        let mixer = InMemoryMixer.xAir()
        let first = inputSwitch(mixer)
        let record = InputSwitchRecord(host: "fake", read: onPreamps, change: oneToFour)
        _ = await first.apply(record)
        await mixer.loseWrites()
        let off = InputSwitchResult.notConfirmed(USBReturnRouting(channels: [1: false, 2: false, 3: false, 4: false]))
        #expect(await first.restore() == off)
        #expect(first.pending == record && first.restoreProblem == off)
    }

    @Test("A new switch clears the last Restore's problem")
    func applyClearsRestoreProblem() async {
        let mixer = InMemoryMixer.xAir()
        let first = inputSwitch(mixer)
        _ = await first.apply(InputSwitchRecord(host: "fake", read: onPreamps, change: oneToFour))
        await mixer.stopAnswering()
        #expect(await first.restore() == .unreachable(.noReply))
        await mixer.answerAgain()
        #expect(await first.apply(InputSwitchRecord(host: "fake", read: onPreamps, change: oneToFour)) == .confirmed)
        #expect(first.restoreProblem == nil)
    }

    @Test("Two switches before a Restore: one Restore puts every input back as it was before the first")
    func secondSwitchMerges() async throws {
        var original = onPreamps
        original.channels[3] = true
        let mixer = InMemoryMixer.xAir(sources: original)
        let first = inputSwitch(mixer)
        await switchFor(Set(1...8), in: first)
        await switchFor(Set(1...12).union([17, 18]), in: first)
        #expect(first.pending?.change.channels.keys.sorted() == [1, 2] + Array(4...12))
        // The merged record is what the next launch loads, and restores from.
        let next = inputSwitch(mixer)
        #expect(next.pending == first.pending)
        #expect(await next.restore() == .confirmed)
        #expect(try await mixer.usbReturns() == original)
    }

    @Test("A switch for another Mixer than the one with a Restore pending is refused: nothing is stored or sent, and the first Restore still works")
    func otherMixerRefused() async throws {
        let mixerA = InMemoryMixer.xAir()
        let mixerB = InMemoryMixer.xAir()
        let inputs = InputSwitch(host: "10.0.0.1", store: store, pause: .zero) { $0 == "10.0.0.1" ? mixerA : mixerB }
        await switchFor([1, 2, 3, 4], in: inputs)
        let first = try #require(inputs.pending)
        inputs.host = "10.0.0.2"
        #expect(inputs.otherMixerPending == "10.0.0.1")
        #expect(await inputs.plan(usbChannels: [5, 6]) == .otherMixerPending("10.0.0.1"))
        let second = InputSwitchRecord(host: "10.0.0.2", read: onPreamps, change: USBReturnRouting(channels: [5: true, 6: true]))
        #expect(await inputs.apply(second) == .otherMixerPending("10.0.0.1"))
        #expect(inputs.pending == first && store.stored == first.stored())
        #expect(await mixerB.queries == 0)
        #expect(await mixerB.writes.isEmpty, "nothing goes to the second Mixer")
        #expect(await inputs.restore() == .confirmed)
        #expect(try await mixerA.usbReturns() == onPreamps)
        #expect(inputs.otherMixerPending == nil)
        guard case .switchNeeded = await inputs.plan(usbChannels: [5, 6]) else {
            Issue.record("once restored, the second Mixer switches as usual")
            return
        }
    }

    @Test("Forget clears the record and sends nothing")
    func forget() async {
        let mixer = InMemoryMixer.xAir(sources: oneToFour)
        store.stored = InputSwitchRecord(host: "fake", read: onPreamps, change: oneToFour).stored()
        let first = inputSwitch(mixer)
        #expect(first.pending != nil)
        first.forget()
        #expect(first.pending == nil && store.stored == nil)
        #expect(await mixer.queries == 0)
        #expect(await mixer.writes.isEmpty)
    }

    @Test("A record stored by today's SoundcheckPlayer is offered at launch, and its Restore puts the inputs and the trims back")
    func oldRecordRestores() async throws {
        // The Mixer as that record left it: 1, 2, 4 and the aux return on USB (3 was already), trims 1 and 7 at 0 dB.
        let mixer = InMemoryMixer.xAir(sources: USBReturnRouting(channels: [1: true, 2: true, 3: true, 4: true], auxReturn: true))
        store.stored = StoredBySoundcheckPlayer.xAir
        let inputs = inputSwitch(mixer)
        #expect(inputs.pending?.host == "192.168.1.1")
        #expect(await inputs.restore() == .confirmed)
        var expected = onPreamps
        expected.channels[3] = true
        #expect(try await mixer.usbReturns() == expected)
        let trims = try await mixer.usbTrims()
        #expect(trims.channels[1] == -6 && trims.channels[7] == 4.5 && trims.channels[2] == 0)
        #expect(inputs.pending == nil && store.stored == nil)
    }

    @Test("A record from before there were trims restores its inputs and writes no trim")
    func recordBeforeTrimsRestores() async throws {
        let mixer = InMemoryMixer.xAir(sources: USBReturnRouting(channels: [1: true, 2: true, 3: true]))
        store.stored = StoredBySoundcheckPlayer.beforeTrims
        let inputs = inputSwitch(mixer)
        #expect(await inputs.restore() == .confirmed)
        #expect(try await mixer.usbReturns().channels.filter(\.value).keys.sorted() == [3])
        #expect(await mixer.writes == [.sources(USBReturnRouting(channels: [1: false, 2: false]))])
        #expect(await mixer.trimQueries == 0)
    }

    @Test("A Restore whose trims don't go back names them and keeps the record")
    func restoreTrimsNotConfirmed() async {
        let mixer = InMemoryMixer.xAir()
        store.stored = InputSwitchRecord(host: "fake", readTrims: USBReturnTrims(channels: [1: -6]), trimChange: USBReturnTrims(channels: [1: 0])).stored()
        let inputs = inputSwitch(mixer)
        await mixer.loseWrites()
        #expect(await inputs.restore() == .trimsNotConfirmed(USBReturnTrims(channels: [1: -6])))
        #expect(inputs.pending != nil)
    }
}

@MainActor
@Suite("Input Switch on an X32 or M32: blocks of 8, in the table the desk is on (#27)")
struct InputSwitchX32Tests {
    let store = InMemoryInputSwitchStore()

    func inputSwitch(_ mixer: any InputSwitchMixer, blocks: Bool = true) -> InputSwitch {
        let inputs = InputSwitch(host: "fake", store: store, pause: .zero) { _ in mixer }
        inputs.switchesBlocks = blocks
        return inputs
    }

    func switchFor(_ usbChannels: Set<Int>, in inputs: InputSwitch) async -> InputSwitchResult? {
        guard case .switchNeeded(let record) = await inputs.plan(usbChannels: usbChannels) else { return nil }
        return await inputs.apply(record)
    }

    @Test("Playing on channels 1-12 plans a switch of inputs 1-16, two whole blocks, and writes nothing yet")
    func plansBlocks() async {
        let mixer = InMemoryMixer.x32()
        guard case .switchNeeded(let record) = await inputSwitch(mixer).plan(usbChannels: Set(1...12)) else {
            Issue.record("two blocks need switching")
            return
        }
        #expect(record.change == USBReturnRouting(channels: oneToSixteen, inputBlocks: X32InputBlocks(table: .record, banks: [0: 16, 1: 17])))
        #expect(record.change.summary == "Channels 1-16")
        #expect(record.read.inputBlocks == X32InputBlocks(table: .record, banks: [0: 0, 1: 1, 2: 2, 3: 3]))
        #expect(await mixer.writes.isEmpty)
    }

    @Test("Unless the app says it switches blocks, an X32 is read but never switched, and nothing is stored")
    func blocksNotOffered() async {
        let mixer = InMemoryMixer.x32()
        let untouched = InputSwitch(host: "fake", store: store, pause: .zero) { _ in mixer }
        #expect(await untouched.plan(usbChannels: Set(1...12)) == .blocksNotOffered)
        #expect(await inputSwitch(InMemoryMixer.x32(banks: [16, 17, 2, 3]), blocks: false).plan(usbChannels: Set(1...12)) == .nothingToSwitch)
        #expect(await mixer.writes.isEmpty)
        #expect(store.stored == nil)
    }

    @Test("Where blocks aren't offered, an X-Air is still planned and switched input by input")
    func xAirWithoutBlocks() async throws {
        let mixer = InMemoryMixer.xAir()
        let inputs = inputSwitch(mixer, blocks: false)
        #expect(await switchFor([1, 2], in: inputs) == .confirmed)
        #expect(await inputs.restore() == .confirmed)
        #expect(try await mixer.usbReturns() == onPreamps)
    }

    @Test("The switch writes the two blocks and nothing else, and Restore puts back the banks that were read, not the defaults")
    func switchesAndRestores() async {
        let mixer = InMemoryMixer.x32(banks: [4, 5, 2, 3])   // a stage box on AES50 A for inputs 1-16
        let inputs = inputSwitch(mixer)
        #expect(await switchFor(Set(1...12), in: inputs) == .confirmed)
        #expect(await mixer.banks() == [16, 17, 2, 3])
        #expect(await mixer.writes == [.sources(USBReturnRouting(channels: oneToSixteen, inputBlocks: X32InputBlocks(table: .record, banks: [0: 16, 1: 17])))])

        #expect(await inputs.restore() == .confirmed)
        #expect(await mixer.banks() == [4, 5, 2, 3])
        #expect(inputs.pending == nil && store.stored == nil)
    }

    @Test("A Restore is never held back: a switch made while blocks were offered is put back where they aren't")
    func restoreNotHeldBack() async {
        let mixer = InMemoryMixer.x32(banks: [4, 5, 2, 3])
        #expect(await switchFor(Set(1...12), in: inputSwitch(mixer)) == .confirmed)
        let later = inputSwitch(mixer, blocks: false)
        #expect(later.pending != nil)
        #expect(await later.restore() == .confirmed)
        #expect(await mixer.banks() == [4, 5, 2, 3])
    }

    @Test("Two X32 switches before a Restore merge, and one Restore puts every block back as it was before the first")
    func twoSwitchesMergedThenRestored() async {
        let mixer = InMemoryMixer.x32(banks: [4, 5, 6, 3])
        let inputs = inputSwitch(mixer)
        #expect(await switchFor(Set(1...8), in: inputs) == .confirmed)
        #expect(await switchFor(Set(1...20), in: inputs) == .confirmed)
        #expect(await mixer.banks() == [16, 17, 18, 3])
        #expect(inputs.pending?.change.inputBlocks == X32InputBlocks(table: .record, banks: [0: 16, 1: 17, 2: 18]))
        #expect(inputs.pending?.read.inputBlocks?.banks[0] == 4, "block 1-8 keeps its first read, not the card")
        #expect(store.stored == inputs.pending?.stored())

        let nextLaunch = inputSwitch(mixer)
        #expect(await nextLaunch.restore() == .confirmed)
        #expect(await mixer.banks() == [4, 5, 6, 3])
    }

    @Test("A desk on PLAY is switched and restored in its PLAY table, and its IN table is never written")
    func deskOnPlay() async {
        let mixer = InMemoryMixer.x32(banks: [4, 1, 2, 3], table: .play)
        let inputs = inputSwitch(mixer)
        guard case .switchNeeded(let record) = await inputs.plan(usbChannels: [1, 2]) else {
            Issue.record("block 1-8 of the PLAY table needs switching")
            return
        }
        #expect(record.change.inputBlocks == X32InputBlocks(table: .play, banks: [0: 16]))
        #expect(await inputs.apply(record) == .confirmed)
        #expect(await mixer.banks(.play) == [16, 1, 2, 3])
        #expect(await inputs.restore() == .confirmed)
        #expect(await mixer.banks(.play) == [4, 1, 2, 3])
        #expect(await mixer.banks(.record) == [0, 1, 2, 3])
    }

    @Test("A second switch after the Record/Play switch was moved is refused: nothing is stored or sent, and the first Restore still works")
    func otherTableRefused() async throws {
        let mixer = InMemoryMixer.x32(banks: [4, 1, 2, 3])
        let inputs = inputSwitch(mixer)
        #expect(await switchFor([1], in: inputs) == .confirmed)
        let first = try #require(inputs.pending)
        let written = await mixer.writes.count

        await mixer.moveRecordPlaySwitch(to: .play)
        #expect(await switchFor([9], in: inputs) == .restoreFirst)
        #expect(inputs.pending == first && store.stored == first.stored())
        #expect(await mixer.writes.count == written, "nothing was sent")

        // The Restore writes the IN table back, but a read shows only the table in use, so with the desk still on
        // PLAY it can't be confirmed and stays pending. Back on Record, it is confirmed.
        #expect(await inputs.restore() != .confirmed)
        #expect(await mixer.banks(.record) == [4, 1, 2, 3])
        #expect(await mixer.banks(.play) == [0, 1, 2, 3], "the PLAY table was never written")
        #expect(inputs.pending == first)
        await mixer.moveRecordPlaySwitch(to: .record)
        #expect(await inputs.restore() == .confirmed)
        #expect(inputs.pending == nil)
    }

    @Test("A switch with blocks is never merged into a pending one without, nor the other way round")
    func shapesNotMerged() async {
        let perInput = InputSwitchRecord(host: "fake", read: onPreamps, change: USBReturnRouting(channels: [1: true]))
        store.stored = perInput.stored()
        let x32 = InMemoryMixer.x32()
        let afterPerInput = inputSwitch(x32)
        #expect(await switchFor([1], in: afterPerInput) == .restoreFirst)
        #expect(afterPerInput.pending == perInput)
        #expect(await x32.writes.isEmpty)
    }

    @Test("A block that doesn't switch is named, and the Restore still puts the other back")
    func partialSwitch() async {
        let mixer = InMemoryMixer.x32()
        await mixer.loseWrites(ofBlocks: [1])
        let inputs = inputSwitch(mixer)
        guard case .notConfirmed(let off) = await switchFor(Set(1...12), in: inputs) else {
            Issue.record("block 9-16 never switched")
            return
        }
        #expect(off.summary == "Channels 9-16")
        #expect(off.inputBlocks == X32InputBlocks(table: .record, banks: [1: 17]))
        #expect(inputs.pending?.confirmedUSBChannels == Array(1...8), "only the block that read back")
        #expect(inputs.pending?.hasUnconfirmedUSB == true)
        await mixer.answerAgain()
        #expect(await inputs.restore() == .confirmed)
        #expect(await mixer.banks() == [0, 1, 2, 3])
    }

    @Test("An X32 that stops answering mid-switch: nothing is known, the Restore stays offered, and works when it is back")
    func stopsMidSwitch() async {
        let mixer = InMemoryMixer.x32(banks: [4, 5, 2, 3])
        await mixer.stopAnswering(afterWrites: 1)
        let inputs = inputSwitch(mixer)
        #expect(await switchFor(Set(1...12), in: inputs) == .unreachable(.noReply))
        #expect(inputs.pending != nil && store.stored != nil)
        #expect(await inputs.restore() == .unreachable(.noReply))
        await mixer.answerAgain()
        #expect(await inputs.restore() == .confirmed)
        #expect(await mixer.banks() == [4, 5, 2, 3])
    }

    @Test("A Restore that reaches the wrong bank is not confirmed, though no input is on the card any more")
    func restoreWrongBank() async {
        let mixer = InMemoryMixer.x32(banks: [4, 5, 2, 3])
        let inputs = inputSwitch(mixer)
        #expect(await switchFor(Set(1...12), in: inputs) == .confirmed)
        // Block 9-16 is put on local inputs by hand at the desk, and the Restore's write of it is lost.
        await mixer.setUSBReturns(USBReturnRouting(inputBlocks: X32InputBlocks(table: .record, banks: [1: 1])))
        await mixer.loseWrites(ofBlocks: [1])
        guard case .notConfirmed(let off) = await inputs.restore() else {
            Issue.record("block 9-16 reads back as local inputs, not AES50 A")
            return
        }
        #expect(off.inputBlocks == X32InputBlocks(table: .record, banks: [1: 5]))
        #expect(Set(off.channels.keys) == Set(9...16))
        #expect(inputs.pending != nil && inputs.restoreProblem == .notConfirmed(off))
    }

    @Test("An X32 record stored by today's SoundcheckPlayer is offered at launch, and its Restore puts the banks back")
    func oldRecordRestores() async {
        let mixer = InMemoryMixer.x32(banks: [16, 17, 2, 3])   // as that record's switch left it
        store.stored = StoredBySoundcheckPlayer.x32
        let inputs = inputSwitch(mixer, blocks: false)
        #expect(inputs.pending?.host == "10.0.0.5")
        #expect(await inputs.restore() == .confirmed)
        #expect(await mixer.banks() == [4, 5, 2, 3])
        #expect(store.stored == nil)
    }
}

/// What the module tells the adapter it makes: whether a Mixer that switches in blocks may be asked for.
@MainActor
@Suite("Input Switch: when a Mixer that switches in blocks may be asked for")
struct InputSwitchAsksForBlocksTests {
    let store = InMemoryInputSwitchStore()

    /// Every "may blocks be asked for" the module handed its adapter factory, in order.
    final class Asked { var blocks: [Bool] = [] }
    let asked = Asked()

    func inputSwitch(_ mixer: InMemoryMixer, blocks: Bool) -> InputSwitch {
        let inputs = InputSwitch(host: "fake", store: store, pause: .zero, mixerAsking: { [asked] _, blocks in
            asked.blocks.append(blocks)
            return mixer
        })
        inputs.switchesBlocks = blocks
        return inputs
    }

    @Test("Not where the app doesn't offer blocks and nothing is pending")
    func notOffered() async {
        _ = await inputSwitch(InMemoryMixer.xAir(), blocks: false).plan(usbChannels: [1])
        #expect(asked.blocks == [false])
    }

    @Test("Where the app offers blocks")
    func offered() async {
        let inputs = inputSwitch(InMemoryMixer.x32(), blocks: true)
        _ = await inputs.plan(usbChannels: [1])
        _ = await inputs.capabilities()
        #expect(asked.blocks == [true, true])
    }

    @Test("And, offered or not, while a record with blocks waits for its Restore; not for a record without")
    func pendingBlocks() async {
        store.stored = StoredBySoundcheckPlayer.x32
        let withBlocks = inputSwitch(InMemoryMixer.x32(banks: [16, 17, 2, 3]), blocks: false)
        #expect(await withBlocks.restore() == .confirmed)
        #expect(asked.blocks == [true])

        store.stored = StoredBySoundcheckPlayer.beforeTrims
        let without = inputSwitch(InMemoryMixer.xAir(sources: USBReturnRouting(channels: [1: true, 2: true])), blocks: false)
        _ = await without.restore()
        #expect(asked.blocks == [true, false])
    }
}
