/// What a family's inputs can do for a virtual soundcheck (#27): how many there are, whether there is an aux return,
/// whether each has a USB trim, and whether they switch to USB one by one or in blocks. The Input Switch module
/// answers with one once the Mixer is identified, so an app's sheet and wording read this, never the family, and
/// never learn a fact from a thrown error (#40).
///
/// The facts are the drivers': an XR18 is the only Mixer they have run on. The X32's and M32's are from the fake
/// X32 and Maillot's emulator, not yet confirmed on real hardware.
public struct InputSwitchCapabilities: Equatable, Sendable {
    /// How a Mixer's inputs go to USB.
    public enum Switching: Equatable, Sendable {
        /// Each input has its own switch: an X-Air's `rtnsw`.
        case perInput
        /// The inputs switch a block at a time: an X32's or M32's input routing, 8 inputs to a block.
        case perBlock
    }

    /// Input channels that can take USB, numbered from 1: USB Channel NN returns on input NN.
    public var inputCount: Int
    /// Whether an aux return takes the two USB Channels after the inputs (an X-Air's 17-18).
    public var hasAuxReturn: Bool
    /// Whether each input's USB return has a trim that can be read and set.
    public var hasTrims: Bool
    public var switching: Switching

    public init(inputCount: Int, hasAuxReturn: Bool, hasTrims: Bool, switching: Switching) {
        self.inputCount = inputCount
        self.hasAuxReturn = hasAuxReturn
        self.hasTrims = hasTrims
        self.switching = switching
    }

    /// How many inputs switch at once where they go by blocks; nil where each input has its own switch.
    public var blockSize: Int? {
        switching == .perBlock ? X32InputBlocks.inputs(ofBlock: 0).count : nil
    }

    /// Every input on USB, or every input off it: what "All to USB" and "All to AD" ask for.
    public func allInputs(onUSB: Bool) -> USBReturnRouting {
        USBReturnRouting(channels: Dictionary(uniqueKeysWithValues: (1...max(inputCount, 1)).prefix(inputCount).map { ($0, onUSB) }),
                         auxReturn: hasAuxReturn ? onUSB : nil)
    }

    /// XR18 and MR18: channels 1-16 and the aux return, each with its own switch and USB trim.
    public static let xAir = InputSwitchCapabilities(inputCount: 16, hasAuxReturn: true, hasTrims: true, switching: .perInput)
    /// X32 and M32: inputs 1-32 in blocks of 8, no aux return, and no USB trim.
    public static let x32 = InputSwitchCapabilities(inputCount: 32, hasAuxReturn: false, hasTrims: false, switching: .perBlock)
}

#if canImport(Network)
extension MixerFamily {
    /// What this family's inputs can do for a switch to USB; nil for a family whose inputs can't be switched from
    /// here (the WING).
    public var inputSwitch: InputSwitchCapabilities? {
        switch self {
        case .xAir: .xAir
        case .x32: .x32
        case .wing: nil
        }
    }
}
#endif
