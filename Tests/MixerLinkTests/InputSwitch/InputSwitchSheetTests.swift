import Foundation
import Testing

@testable import MixerLink

private let onPreamps = InputSwitchCapabilities.xAir.allInputs(onUSB: false)
private let flatTrims = USBReturnTrims(channels: Dictionary(uniqueKeysWithValues: (1...16).map { ($0, 0.0) }), auxReturn: 0)

@MainActor
@Suite("Input Switch from a Mixer sheet: what the Mixer can do, inputs one by one or all, and the USB trims (#27, #40)")
struct InputSwitchSheetTests {
    let store = InMemoryInputSwitchStore()

    func inputSwitch(_ mixer: any InputSwitchMixer, host: String? = "fake") -> InputSwitch {
        let inputs = InputSwitch(host: host, store: store, pause: .zero) { _ in mixer }
        inputs.switchesBlocks = true
        return inputs
    }

    var storedRecord: InputSwitchRecord? { store.stored.flatMap(InputSwitchRecord.init(stored:)) }

    // MARK: What the Mixer can do

    @Test("Each family answers with what its inputs can do, before anything is read or written")
    func capabilities() async {
        let xAir = InMemoryMixer.xAir()
        #expect(await inputSwitch(xAir).capabilities() == .success(.xAir))
        #expect(await inputSwitch(InMemoryMixer.x32()).capabilities() == .success(.x32))
        #expect(await xAir.writes.isEmpty)
        #expect(await xAir.trimQueries == 0)
    }

    @Test("A Mixer that doesn't answer has no capabilities to give, and says what happened; with no address nothing is asked")
    func capabilitiesUnknown() async {
        let mixer = InMemoryMixer.x32()
        #expect(await inputSwitch(mixer, host: nil).capabilities() == nil)
        #expect(await mixer.queries == 0)
        await mixer.stopAnswering(.hostNotFound)
        #expect(await inputSwitch(mixer).capabilities() == .failure(.hostNotFound))
    }

    // MARK: Inputs

    @Test("Flipping one input to USB writes only that input, stored first with what was read")
    func flipOne() async throws {
        let mixer = InMemoryMixer.xAir()
        #expect(await inputSwitch(mixer).setSources(USBReturnRouting(channels: [5: true])) == .confirmed)
        var expected = onPreamps
        expected.channels[5] = true
        #expect(try await mixer.usbReturns() == expected)
        #expect(await mixer.writes == [.sources(USBReturnRouting(channels: [5: true]))])
        #expect(storedRecord?.change == USBReturnRouting(channels: [5: true]))
        #expect(storedRecord?.read.channels[5] == false)
    }

    @Test("All to USB puts channels 1-16 and the aux return on USB; all to AD puts back only the ones that were on USB, and Restore undoes it")
    func allInputs() async throws {
        let toUSB = InMemoryMixer.xAir()
        #expect(await inputSwitch(toUSB).setAllSources(onUSB: true) == .confirmed)
        #expect(try await toUSB.usbReturns() == InputSwitchCapabilities.xAir.allInputs(onUSB: true))

        let original = USBReturnRouting(channels: [2: true], auxReturn: true)
        let mixer = InMemoryMixer.xAir(sources: original)
        let sheet = InputSwitch(host: "fake", store: InMemoryInputSwitchStore(), pause: .zero) { _ in mixer }
        #expect(await sheet.setAllSources(onUSB: false) == .confirmed)
        #expect(try await mixer.usbReturns() == onPreamps)
        #expect(sheet.pending?.change == USBReturnRouting(channels: [2: false], auxReturn: false), "only what changed")
        #expect(await sheet.restore() == .confirmed)
        #expect(try await mixer.usbReturns().channels[2] == true)
        #expect(try await mixer.usbReturns().auxReturn == true)
    }

    @Test("Inputs already as wanted write nothing and leave nothing to restore")
    func nothingToFlip() async {
        let mixer = InMemoryMixer.xAir()
        let sheet = inputSwitch(mixer)
        #expect(await sheet.setAllSources(onUSB: false) == .confirmed)
        #expect(await mixer.writes.isEmpty)
        #expect(sheet.pending == nil && store.stored == nil)
    }

    @Test("An X32 or M32 can't set one input, nor all of them one by one: refused as blocks only, nothing stored or sent")
    func blocksOnly() async {
        let mixer = InMemoryMixer.x32()
        let sheet = inputSwitch(mixer)
        #expect(await sheet.setSources(USBReturnRouting(channels: [3: true])) == .blocksOnly)
        #expect(await sheet.setAllSources(onUSB: true) == .blocksOnly)
        #expect(await mixer.writes.isEmpty)
        #expect(store.stored == nil)
    }

    // MARK: Trims

    @Test("Set all USB trims to 0 dB changes only the trims that aren't 0, and Restore puts them back")
    func zeroTrims() async throws {
        let trims = USBReturnTrims(channels: [1: -6, 7: 4.5], auxReturn: -18)
        let mixer = InMemoryMixer.xAir(trims: trims)
        let sheet = inputSwitch(mixer)
        #expect(await sheet.setAllUSBTrimsToZero() == .confirmed)
        #expect(try await mixer.usbTrims() == flatTrims)
        #expect(try await mixer.usbReturns() == onPreamps, "no input was switched")
        #expect(await mixer.writes == [.trims(USBReturnTrims(channels: [1: 0, 7: 0], auxReturn: 0))])
        #expect(storedRecord?.trimChange == USBReturnTrims(channels: [1: 0, 7: 0], auxReturn: 0))
        #expect(await sheet.restore() == .confirmed)
        let after = try await mixer.usbTrims()
        #expect(after.channels[1] == -6 && after.channels[7] == 4.5 && after.auxReturn == -18)
        #expect(sheet.pending == nil)
    }

    @Test("An X32 or M32 has no USB trims: the answer is noTrims, with no trim asked for or written, and nothing thrown (#40)")
    func x32HasNoTrims() async {
        let mixer = InMemoryMixer.x32()
        let sheet = inputSwitch(mixer)
        #expect(await sheet.setAllUSBTrimsToZero() == .noTrims)
        #expect(await mixer.trimQueries == 0, "the module knew before it asked")
        #expect(await mixer.writes.isEmpty)
        #expect(store.stored == nil)
    }

    @Test("An X-Air has USB trims, so the same call reads and sets them (#40)")
    func xAirHasTrims() async {
        let mixer = InMemoryMixer.xAir(trims: USBReturnTrims(channels: [3: 6]))
        #expect(await inputSwitch(mixer).setAllUSBTrimsToZero() == .confirmed)
        #expect(await mixer.trimQueries >= 1)
    }

    // MARK: Together, and when it goes wrong

    @Test("Restore after a Play switch and sheet changes puts back every source and trim as first read")
    func restoreAfterPlayAndSheet() async throws {
        var original = onPreamps
        original.channels[10] = true
        let trims = USBReturnTrims(channels: [1: -6, 2: 3])
        let mixer = InMemoryMixer.xAir(sources: original, trims: trims)
        let sheet = inputSwitch(mixer)
        for (step, usbChannels) in [Set([1, 2, 3, 4]), Set([3, 4, 5])].enumerated() {
            guard case .switchNeeded(let record) = await sheet.plan(usbChannels: usbChannels) else {
                Issue.record("expected a switch")
                return
            }
            #expect(await sheet.apply(record) == .confirmed)
            guard step == 0 else { continue }
            // Between the two Play switches, the sheet: 3 back to AD, 9 to USB, 10 to AD, and the trims to 0 dB.
            #expect(await sheet.setSources(USBReturnRouting(channels: [3: false, 9: true, 10: false])) == .confirmed)
            #expect(await sheet.setAllUSBTrimsToZero() == .confirmed)
        }
        let nextLaunch = inputSwitch(mixer)
        #expect(await nextLaunch.restore() == .confirmed)
        #expect(try await mixer.usbReturns() == original)
        let after = try await mixer.usbTrims()
        #expect(after.channels[1] == -6 && after.channels[2] == 3 && after.channels[3] == 0)
        #expect(nextLaunch.pending == nil && store.stored == nil)
    }

    @Test("A Mixer that doesn't answer: the sheet reports unreachable with what happened, and writes and stores nothing")
    func unreachable() async {
        let mixer = InMemoryMixer.xAir(trims: USBReturnTrims(channels: [1: -6]))
        await mixer.stopAnswering()
        let sheet = inputSwitch(mixer)
        #expect(await sheet.setSources(USBReturnRouting(channels: [1: true])) == .unreachable(.noReply))
        #expect(await sheet.setAllSources(onUSB: true) == .unreachable(.noReply))
        #expect(await sheet.setAllUSBTrimsToZero() == .unreachable(.noReply))
        #expect(await mixer.writes.isEmpty)
        #expect(sheet.pending == nil && store.stored == nil)
    }

    @Test("Writes that don't arrive are not confirmed, naming what's off, and stay pending for Restore")
    func notConfirmed() async {
        let mixer = InMemoryMixer.xAir(trims: USBReturnTrims(channels: [1: -6]))
        await mixer.loseWrites()
        let sheet = inputSwitch(mixer)
        #expect(await sheet.setSources(USBReturnRouting(channels: [4: true])) == .notConfirmed(USBReturnRouting(channels: [4: true])))
        #expect(await sheet.setAllUSBTrimsToZero() == .trimsNotConfirmed(USBReturnTrims(channels: [1: 0])))
        #expect(sheet.pending?.change == USBReturnRouting(channels: [4: true]))
        #expect(sheet.pending?.trimChange == USBReturnTrims(channels: [1: 0]))
    }

    @Test("With no Mixer set up, the sheet asks and sends nothing")
    func notSetUp() async {
        let mixer = InMemoryMixer.xAir()
        let sheet = inputSwitch(mixer, host: nil)
        #expect(await sheet.setSources(USBReturnRouting(channels: [1: true])) == nil)
        #expect(await sheet.setAllSources(onUSB: true) == nil)
        #expect(await sheet.setAllUSBTrimsToZero() == nil)
        #expect(await mixer.queries == 0)
    }

    @Test("While a Restore is pending on another Mixer, the sheet's changes are refused, and nothing reaches this one")
    func otherMixerRefused() async {
        let mixerA = InMemoryMixer.xAir()
        let mixerB = InMemoryMixer.xAir(trims: USBReturnTrims(channels: [1: -6]))
        let sheet = InputSwitch(host: "10.0.0.1", store: store, pause: .zero) { $0 == "10.0.0.1" ? mixerA : mixerB }
        #expect(await sheet.setSources(USBReturnRouting(channels: [1: true])) == .confirmed)
        let first = sheet.pending
        sheet.host = "10.0.0.2"
        #expect(await sheet.setSources(USBReturnRouting(channels: [7: true])) == .otherMixerPending("10.0.0.1"))
        #expect(await sheet.setAllSources(onUSB: true) == .otherMixerPending("10.0.0.1"))
        #expect(await sheet.setAllUSBTrimsToZero() == .otherMixerPending("10.0.0.1"))
        #expect(await mixerB.queries == 0)
        #expect(await mixerB.writes.isEmpty)
        #expect(sheet.pending == first)
    }
}
