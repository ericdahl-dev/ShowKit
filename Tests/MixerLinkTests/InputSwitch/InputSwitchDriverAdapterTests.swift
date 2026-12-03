#if canImport(Network)
import Foundation
import Synchronization
import Testing

@testable import MixerLink

private let xAirPort = MixerFamily.xAir.probe.port
private let x32Port = MixerFamily.x32.probe.port

/// A driver for a port where nothing answers.
private func nobody() -> FakeMixerDriver {
    FakeMixerDriver(.init(problem: .noReply(host: "in-memory")))
}

/// The Mixer Link's own detection over in-memory drivers: `xAir` answers on the X-Air's port and `x32` on the X32's,
/// and nothing answers where one is nil.
private func detecting(xAir: InMemoryMixer? = nil, x32: InMemoryMixer? = nil, wing: Bool = false) -> DetectingMixerDriver {
    var candidates = [DetectingMixerDriver.Candidate(family: .xAir, port: xAirPort), .init(family: .x32, port: x32Port)]
    if wing { candidates = [.init(family: .wing, port: MixerFamily.wing.probe.port)] }
    return DetectingMixerDriver(host: "in-memory", candidates: candidates, timeout: .seconds(1)) { family, _, _ in
        if family == .xAir, let xAir { return InMemoryXAirDriver(mixer: xAir) }
        if family == .x32, let x32 { return InMemoryX32Driver(mixer: x32) }
        if family == .wing {
            return FakeMixerDriver(.init(identity: MixerIdentity(networkName: "WING", model: "ngc-full", firmware: "3.0")))
        }
        return nobody()
    }
}

/// The Input Switch module on the Mixer Link's drivers (#27): the same in-memory Mixers, now at the driver seam, under
/// a real `DetectingMixerDriver`. No sockets. Nothing here ran on a real Mixer.
@MainActor
@Suite("Input Switch over the Mixer Link drivers")
struct InputSwitchDriverAdapterTests {
    let store = InMemoryInputSwitchStore()

    func inputSwitch(_ driver: DetectingMixerDriver) -> InputSwitch {
        let inputs = InputSwitch(host: "in-memory", store: store, pause: .zero) { _ in InputSwitchDriverAdapter(driver: driver) }
        inputs.switchesBlocks = true
        return inputs
    }

    @Test("An X-Air is found, says what it can do, and is switched, trimmed and restored through its driver")
    func xAir() async throws {
        let mixer = InMemoryMixer.xAir(trims: USBReturnTrims(channels: [1: -6]))
        let inputs = inputSwitch(detecting(xAir: mixer))
        #expect(await inputs.capabilities() == .success(.xAir))
        guard case .switchNeeded(let record) = await inputs.plan(usbChannels: [1, 2, 17]) else {
            Issue.record("three inputs need switching")
            return
        }
        #expect(record.change == USBReturnRouting(channels: [1: true, 2: true], auxReturn: true))
        #expect(await inputs.apply(record) == .confirmed)
        #expect(await inputs.setAllUSBTrimsToZero() == .confirmed)
        #expect(try await mixer.usbTrims().channels[1] == 0)
        #expect(await inputs.restore() == .confirmed)
        #expect(try await mixer.usbReturns() == InputSwitchCapabilities.xAir.allInputs(onUSB: false))
        #expect(try await mixer.usbTrims().channels[1] == -6)
    }

    @Test("An X32 is found on its own port, and two switches merge and restore through its driver")
    func x32() async {
        let mixer = InMemoryMixer.x32(banks: [4, 5, 6, 3])
        let inputs = inputSwitch(detecting(x32: mixer))
        #expect(await inputs.capabilities() == .success(.x32))
        for usbChannels in [Set(1...8), Set(1...20)] {
            guard case .switchNeeded(let record) = await inputs.plan(usbChannels: usbChannels) else {
                Issue.record("each Take needs a block switched")
                return
            }
            #expect(await inputs.apply(record) == .confirmed)
        }
        #expect(await mixer.banks() == [16, 17, 18, 3])
        #expect(await inputs.restore() == .confirmed)
        #expect(await mixer.banks() == [4, 5, 6, 3])
    }

    @Test("An X32's trims: the capabilities say none, and setting them answers noTrims without asking the driver, which would throw (#40)")
    func x32HasNoTrims() async {
        let mixer = InMemoryMixer.x32()
        let driver = detecting(x32: mixer)
        let inputs = inputSwitch(driver)
        #expect(await inputs.capabilities() == .success(.x32))
        #expect(await inputs.setAllUSBTrimsToZero() == .noTrims)
        #expect(await mixer.trimQueries == 0)
        // What a caller got before, and still gets if it asks the driver itself: a cast that succeeds, then a throw.
        #expect((driver as Any) is any USBTrimControl)
        await #expect(throws: MixerLinkProblem.self) { try await driver.usbTrims() }
    }

    @Test("A Mixer whose inputs can't be switched from here (a WING) says so, as what happened and not as wording")
    func wing() async {
        let inputs = inputSwitch(detecting(wing: true))
        #expect(await inputs.capabilities() == .failure(.notSwitchable))
        #expect(await inputs.plan(usbChannels: [1]) == .unreachable(.notSwitchable))
    }

    @Test("When nothing answers, or the network is the problem, the result says which, with no app's name in it (#41)")
    func problems() async {
        #expect(await inputSwitch(detecting()).plan(usbChannels: [1]) == .unreachable(.noReply))
        let mixer = InMemoryMixer.xAir()
        await mixer.stopAnswering(.localNetworkDenied)
        #expect(await inputSwitch(detecting(xAir: mixer)).plan(usbChannels: [1]) == .unreachable(.localNetworkDenied))
        #expect(await inputSwitch(detecting(xAir: mixer)).capabilities() == .failure(.localNetworkDenied))
    }

    @Test("Each Mixer Link problem becomes what happened, without its message")
    func problemMapping() {
        #expect(InputSwitchProblem(MixerLinkProblem.noReply(host: "10.0.0.1")) == .noReply)
        #expect(InputSwitchProblem(MixerLinkProblem.networkUnreachable) == .networkUnreachable)
        #expect(InputSwitchProblem(MixerLinkProblem.localNetworkDenied) == .localNetworkDenied)
        #expect(InputSwitchProblem(MixerLinkProblem.invalidAddress("x y")) == .invalidAddress)
        #expect(InputSwitchProblem(MixerLinkProblem.hostNotFound("xr18.local")) == .hostNotFound)
        #expect(InputSwitchProblem(MixerLinkProblem.cantConnect(host: "10.0.0.1", port: 10024, code: 48)) == .cantConnect(port: 10024, code: 48))
        #expect(InputSwitchProblem(MixerLinkProblem.other("odd")) == .other("odd"))
    }
}

/// Which families the module asks at an address. Where the app doesn't offer blocks, only an X-Air is asked, as
/// SoundcheckPlayer does today, so an X32 is never even probed; a Restore record with blocks is still asked of
/// whichever family answers, so an update can't leave it without its Restore.
@MainActor
@Suite("Input Switch at an address: which families are asked")
struct InputSwitchAtAddressTests {
    let store = InMemoryInputSwitchStore()
    /// Every family a driver was made for.
    final class Asked: Sendable {
        let families = Mutex<[MixerFamily]>([])
    }
    let asked = Asked()

    func inputSwitch(x32 mixer: InMemoryMixer, blocks: Bool) -> InputSwitch {
        let drivers = InputSwitch.drivers(port: xAirPort, timeout: .seconds(1)) { [asked] family, _, _ in
            asked.families.withLock { $0.append(family) }
            if family == .x32 { return InMemoryX32Driver(mixer: mixer) }
            return nobody()
        }
        let inputs = InputSwitch(host: "in-memory", store: store, pause: .zero, mixerAsking: drivers)
        inputs.switchesBlocks = blocks
        return inputs
    }

    @Test("Where blocks aren't offered and nothing is pending, only an X-Air is asked: an X32 at the address is never touched")
    func xAirOnly() async {
        let mixer = InMemoryMixer.x32()
        #expect(await inputSwitch(x32: mixer, blocks: false).plan(usbChannels: [1]) == .unreachable(.noReply))
        #expect(asked.families.withLock { $0 } == [.xAir])
        #expect(await mixer.queries == 0)
    }

    @Test("Where blocks are offered, every family is asked, and the X32 that answers is planned")
    func allFamilies() async {
        let mixer = InMemoryMixer.x32()
        guard case .switchNeeded(let record) = await inputSwitch(x32: mixer, blocks: true).plan(usbChannels: [1]) else {
            Issue.record("the X32 answers on its own port")
            return
        }
        #expect(record.change.inputBlocks == X32InputBlocks(table: .record, banks: [0: 16]))
        #expect(asked.families.withLock { $0.contains(.x32) })
    }

    @Test("A stored record with blocks is restored on the X32 even where blocks aren't offered any more")
    func pendingBlocksStillRestored() async {
        let mixer = InMemoryMixer.x32(banks: [16, 17, 2, 3])
        store.stored = StoredBySoundcheckPlayer.x32
        let inputs = inputSwitch(x32: mixer, blocks: false)
        #expect(await inputs.restore() == .confirmed)
        #expect(await mixer.banks() == [4, 5, 2, 3])
    }
}
#endif
