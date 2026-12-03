import MixerLink
import Testing

/// What each family's inputs can do for a virtual soundcheck (#27), asked before anything is read or written. Facts
/// from the drivers and the fakes only: an XR18 is the only Mixer these have run on; not yet confirmed on a real X32
/// or M32.
@Suite("Input switch capabilities")
struct InputSwitchCapabilitiesTests {
    @Test("An X-Air has 16 inputs and an aux return, switches input by input, and has USB trims")
    func xAir() {
        let xAir = InputSwitchCapabilities.xAir
        #expect(xAir.inputCount == 16)
        #expect(xAir.hasAuxReturn)
        #expect(xAir.hasTrims)
        #expect(xAir.switching == .perInput)
        #expect(xAir.blockSize == nil)
    }

    @Test("An X32 or M32 has 32 inputs and no aux return, switches by blocks of 8, and has no USB trims (#40)")
    func x32() {
        let x32 = InputSwitchCapabilities.x32
        #expect(x32.inputCount == 32)
        #expect(!x32.hasAuxReturn)
        #expect(!x32.hasTrims)
        #expect(x32.switching == .perBlock)
        #expect(x32.blockSize == 8)
    }

    @Test("Every input, on USB or off: 1-16 and the aux return on an X-Air, 1-32 and no aux return on an X32")
    func allInputs() {
        let xAir = InputSwitchCapabilities.xAir.allInputs(onUSB: true)
        #expect(xAir.channels == Dictionary(uniqueKeysWithValues: (1...16).map { ($0, true) }))
        #expect(xAir.auxReturn == true)
        #expect(InputSwitchCapabilities.xAir.allInputs(onUSB: false).auxReturn == false)
        let x32 = InputSwitchCapabilities.x32.allInputs(onUSB: false)
        #expect(x32.channels == Dictionary(uniqueKeysWithValues: (1...32).map { ($0, false) }))
        #expect(x32.auxReturn == nil)
    }
}

#if canImport(Network)
@Suite("Input switch capabilities, by family")
struct InputSwitchFamilyTests {
    @Test("The X-Air and the X32 each answer with their own; the WING has none, as its inputs can't be switched from here")
    func families() {
        #expect(MixerFamily.xAir.inputSwitch == .xAir)
        #expect(MixerFamily.x32.inputSwitch == .x32)
        #expect(MixerFamily.wing.inputSwitch == nil)
    }
}
#endif
