/// Which Mixer inputs take their signal from USB instead of their preamp (SoundcheckPlayer #8): on an X-Air, input
/// channels 1-16 (`/ch/NN/preamp/rtnsw`) and the aux return (`/rtn/aux/preamp/rtnsw`). A virtual soundcheck switches
/// the Take's channels to USB, and afterwards puts back exactly what it read. Codable, so the app can keep what it
/// changed and offer to restore it even after a crash.
///
/// An X32 or M32 has no switch per input (SoundcheckPlayer #104): its inputs take the card in blocks of 8, so a
/// routing read from one also carries `inputBlocks`, and switching and restoring go by block.
public struct USBReturnRouting: Equatable, Sendable, Codable {
    /// Input channel (from 1) to whether it takes USB. Only the channels read, or to be written. On an X32 these are
    /// its inputs In01-In32, which channel NN listens to unless its source was moved: true when USB Channel NN arrives
    /// there. They say what a block write changes; the X32 driver writes only `inputBlocks`.
    public var channels: [Int: Bool]
    /// Whether the aux return takes USB; nil when not read, or not to be written.
    public var auxReturn: Bool?
    /// X32 and M32 only: what each block of 8 inputs takes. Nil on an X-Air, and in a switch saved before the X32 was
    /// supported.
    public var inputBlocks: X32InputBlocks?

    public init(channels: [Int: Bool] = [:], auxReturn: Bool? = nil, inputBlocks: X32InputBlocks? = nil) {
        self.channels = channels
        self.auxReturn = auxReturn
        self.inputBlocks = inputBlocks
    }

    public var isEmpty: Bool { channels.isEmpty && auxReturn == nil && (inputBlocks?.banks.isEmpty ?? true) }

    /// The input a USB Channel (from 1) returns to on an XR18: USB 1-16 to channels 1-16, 17-18 to the aux return.
    public enum Input: Equatable, Hashable, Sendable {
        case channel(Int)
        case auxReturn
    }

    public static func xAirInput(ofUSBChannel usbChannel: Int) -> Input? {
        switch usbChannel {
        case 1...16: .channel(usbChannel)
        case 17, 18: .auxReturn
        default: nil
        }
    }

    /// The writes that put `usbChannels` on USB, from this routing as read: only inputs that aren't on USB already.
    /// Empty when nothing needs to change.
    ///
    /// On an X32 or M32 (a routing with `inputBlocks`) a whole block of 8 switches at once: USB Channels 1-12 switch
    /// inputs 1-16. `channels` then lists every input of each block that switches, so the operator is asked about all
    /// 16, and `inputBlocks` holds the blocks to write.
    public func switchingOn(usbChannels: Set<Int>) -> USBReturnRouting {
        if let inputBlocks { return switchingOn(usbChannels: usbChannels, blocks: inputBlocks) }
        var change = USBReturnRouting()
        for input in Set(usbChannels.compactMap(Self.xAirInput(ofUSBChannel:))) {
            switch input {
            case .channel(let number) where channels[number] != true: change.channels[number] = true
            case .auxReturn where auxReturn != true: change.auxReturn = true
            default: break
            }
        }
        return change
    }

    private func switchingOn(usbChannels: Set<Int>, blocks: X32InputBlocks) -> USBReturnRouting {
        var change = USBReturnRouting()
        var banks: [Int: Int] = [:]
        for block in Set(usbChannels.compactMap(X32InputBlocks.block(ofInput:))) {
            let card = X32InputBlocks.cardBank(ofBlock: block)
            guard blocks.banks[block] != card else { continue }
            banks[block] = card
            for input in X32InputBlocks.inputs(ofBlock: block) { change.channels[input] = true }
        }
        if !banks.isEmpty { change.inputBlocks = X32InputBlocks(table: blocks.table, banks: banks) }
        return change
    }

    /// The writes that undo `change`, from this routing as read before it: each input `change` touched, back to what
    /// was read. An input that wasn't read goes back to its preamp (off), the desk's default. An X32 block goes back
    /// to the bank that was read, in the table `change` wrote; one that wasn't read, to its local inputs, the desk's
    /// default.
    public func restoring(_ change: USBReturnRouting) -> USBReturnRouting {
        var restore = USBReturnRouting()
        for number in change.channels.keys { restore.channels[number] = channels[number] ?? false }
        if change.auxReturn != nil { restore.auxReturn = auxReturn ?? false }
        if let changed = change.inputBlocks {
            var banks: [Int: Int] = [:]
            for block in changed.banks.keys {
                banks[block] = inputBlocks?.banks[block] ?? X32InputBlocks.localBank(ofBlock: block)
            }
            restore.inputBlocks = X32InputBlocks(table: changed.table, banks: banks)
        }
        return restore
    }

    /// What of this routing, as written, `readBack` doesn't show: empty when the Mixer reads back all of it. OSC over
    /// UDP never says whether a write arrived, so only reading the Mixer again can.
    ///
    /// An X32 block counts only when it reads back as the same bank in the same table: a block restored to AES50 that
    /// reads back as local inputs is off, though neither is the card. Its inputs are then listed too.
    public func unconfirmed(in readBack: USBReturnRouting) -> USBReturnRouting {
        var off = USBReturnRouting()
        for (number, on) in channels where readBack.channels[number] != on { off.channels[number] = on }
        if let auxReturn, readBack.auxReturn != auxReturn { off.auxReturn = auxReturn }
        guard let wanted = inputBlocks else { return off }
        let sameTable = readBack.inputBlocks?.table == wanted.table
        let banks = wanted.banks.filter { !sameTable || readBack.inputBlocks?.banks[$0.key] != $0.value }
        guard !banks.isEmpty else { return off }
        off.inputBlocks = X32InputBlocks(table: wanted.table, banks: banks)
        for block in banks.keys {
            for input in X32InputBlocks.inputs(ofBlock: block) {
                if let on = channels[input] { off.channels[input] = on }
            }
        }
        return off
    }

    /// For the operator, before switching: "Channels 1-4, 7 and the aux return", "Channel 3", "The aux return".
    public var summary: String {
        let on = channels.filter(\.value).keys.sorted()
        var parts = Self.ranges(on)
        if !parts.isEmpty { parts[0] = (on.count == 1 ? "Channel " : "Channels ") + parts[0] }
        if auxReturn == true { parts.append(parts.isEmpty ? "The aux return" : "the aux return") }
        guard let last = parts.last else { return "Nothing" }
        return parts.count == 1 ? last : parts.dropLast().joined(separator: ", ") + " and " + last
    }

    private static func ranges(_ numbers: [Int]) -> [String] {
        var out: [String] = []
        var index = 0
        while index < numbers.count {
            var end = index
            while end + 1 < numbers.count, numbers[end + 1] == numbers[end] + 1 { end += 1 }
            out.append(end > index ? "\(numbers[index])-\(numbers[end])" : "\(numbers[index])")
            index = end + 1
        }
        return out
    }
}

/// What each block of 8 inputs on an X32 or M32 takes (SoundcheckPlayer #104), from `/config/routing/IN/1-8` …
/// `25-32`, or `/config/routing/PLAY/…` when the desk's Record/Play switch is on Play. A block's value is a bank
/// number, the same in both tables: 0-3 local AN1-8 … AN25-32, 4-9 AES50 A, 10-15 AES50 B, 16-19 CARD1-8 … CARD25-32,
/// 20-23 User In (firmware 4.0 and above).
///
/// The numbers are those of Patrick-Gilles Maillot's X32 emulator (`X32.c`, `XRtgin`) and of Bitfocus Companion's X32
/// module. Not yet confirmed on real hardware.
public struct X32InputBlocks: Equatable, Sendable, Codable {
    /// The two tables of input routing an X32 keeps: the desk's inputs take one or the other, by its Record/Play
    /// switch (`/config/routing/routswitch`).
    public enum Table: String, Sendable, Codable {
        /// Record, the stage: `/config/routing/IN/…`. The only table on firmware from before the switch.
        case record = "IN"
        /// Play: `/config/routing/PLAY/…`.
        case play = "PLAY"
    }

    /// The table these blocks were read from, or are to be written to.
    public var table: Table
    /// Block (0 for inputs 1-8 … 3 for inputs 25-32) to its bank number. Only the blocks read, or to be written.
    public var banks: [Int: Int]

    public init(table: Table, banks: [Int: Int]) {
        self.table = table
        self.banks = banks
    }

    /// The blocks, as the X32 names them in its addresses.
    public static let blockNames = ["1-8", "9-16", "17-24", "25-32"]
    /// Every bank number an input block can take.
    public static let bankNumbers = 0...23

    /// The block (0-3) input `input` (1-32) is in; nil for any other number. USB Channel NN returns on input NN.
    public static func block(ofInput input: Int) -> Int? {
        (1...32).contains(input) ? (input - 1) / 8 : nil
    }

    /// The 8 inputs of `block`: 1...8 for block 0.
    public static func inputs(ofBlock block: Int) -> ClosedRange<Int> {
        (block * 8 + 1)...(block * 8 + 8)
    }

    /// The bank that puts USB Channel NN on input NN for the inputs of `block`: CARD1-8 for block 0.
    public static func cardBank(ofBlock block: Int) -> Int { 16 + block }

    /// The desk's default for `block`: its own local inputs, AN1-8 for block 0.
    public static func localBank(ofBlock block: Int) -> Int { block }

    /// Whether each input of the blocks read takes its own USB Channel.
    public var inputsOnUSB: [Int: Bool] {
        var inputs: [Int: Bool] = [:]
        for (block, bank) in banks {
            for input in Self.inputs(ofBlock: block) { inputs[input] = bank == Self.cardBank(ofBlock: block) }
        }
        return inputs
    }
}

#if canImport(Network)
/// A driver that can read and set which inputs take USB (SoundcheckPlayer #8): the X-Air, and the X32 and M32 by
/// blocks of 8 (SoundcheckPlayer #104). Not the WING yet.
public protocol USBReturnControl: Sendable {
    /// Reads every input's USB switch: on an X-Air, channels 1-16 and the aux return when it answers; on an X32,
    /// inputs 1-32 with the blocks they come from.
    func usbReturns() async throws(MixerLinkProblem) -> USBReturnRouting
    /// Writes exactly the inputs `routing` lists, nothing else. On an X32, exactly the blocks in its `inputBlocks`.
    func setUSBReturns(_ routing: USBReturnRouting) async
}
#endif
