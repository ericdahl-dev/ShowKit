#if canImport(Network)
import OSC

/// The X32's and M32's inputs on the card, for a virtual soundcheck (SoundcheckPlayer #104).
///
/// An X32 has no USB switch per input like the X-Air's `rtnsw`. Its inputs In01-In32 are routed in blocks of 8:
/// `/config/routing/IN/1-8`, `9-16`, `17-24` and `25-32`, each an int naming a bank (`X32InputBlocks`), and
/// CARD1-8 … CARD25-32 (16-19) are the card's USB Channels. So a block of 8 inputs switches to the card at once, by
/// writing its bank, and Restore writes back the bank that was read. Nothing else is written: no channel's
/// `config/source`, not the card's own routing, not the Record/Play switch.
///
/// The desk keeps a second table, `/config/routing/PLAY/…`, and takes its inputs from it instead when its Record/Play
/// switch, `/config/routing/routswitch`, is 1 (0 is Record, the IN table). The table in use is the one read and
/// written here, so a desk left on Play is switched and restored in its Play table. Firmware from before the switch
/// doesn't answer it and is read from the IN table.
///
/// Addresses and numbers from Patrick-Gilles Maillot's X32 emulator (`X32CfgMain.h` and `X32.c` in
/// pmaillot/X32-Behringer, which answers as firmware 4.06) and Bitfocus Companion's X32 module. Companion reads the
/// switch at `/config/routing/routswitch` but sets it at `/-config/routing/routswitch`; this driver only reads it.
/// Checked against the fake X32 and the simulator's scene only: not yet confirmed on real hardware.
extension X32Driver: USBReturnControl {
    public func usbReturns() async throws(MixerLinkProblem) -> USBReturnRouting {
        // The IN table first: every firmware answers it, so a Mixer that is gone costs one timeout.
        var blocks = X32InputBlocks(table: .record, banks: try await banks(of: .record))
        if await inputTable() == .play {
            blocks = X32InputBlocks(table: .play, banks: try await banks(of: .play))
        }
        return USBReturnRouting(channels: blocks.inputsOnUSB, inputBlocks: blocks)
    }

    /// Writes exactly the blocks in `routing.inputBlocks`, to its table. A routing without them, as an X-Air's, writes
    /// nothing: the X32 can't switch one input by itself.
    public func setUSBReturns(_ routing: USBReturnRouting) async {
        guard let blocks = routing.inputBlocks else { return }
        for (block, bank) in blocks.banks.sorted(by: { $0.key < $1.key })
        where X32InputBlocks.blockNames.indices.contains(block) && X32InputBlocks.bankNumbers.contains(bank) {
            await client.send(OSCMessage(Self.blockAddress(blocks.table, block), [.int(Int32(bank))]))
        }
    }

    /// The table the desk's inputs take, by its Record/Play switch: Play when the switch answers 1, else Record, also
    /// on firmware from before the switch, which doesn't answer it. The one place both the USB returns and the
    /// Sources' names (`sources(usbChannelCount:)`, #39) take the table from.
    func inputTable() async -> X32InputBlocks.Table {
        (try? await queries.int(at: Self.routingSwitch)) == 1 ? .play : .record
    }

    private func banks(of table: X32InputBlocks.Table) async throws(MixerLinkProblem) -> [Int: Int] {
        var banks: [Int: Int] = [:]
        for block in X32InputBlocks.blockNames.indices {
            banks[block] = Int(try await queries.int(at: Self.blockAddress(table, block)))
        }
        return banks
    }

    /// The desk's Record/Play switch: 0 when its inputs take the IN table, 1 when they take the PLAY table. Not yet
    /// confirmed on real hardware.
    static let routingSwitch = "/config/routing/routswitch"

    /// `/config/routing/IN/1-8` … `25-32`, or `/config/routing/PLAY/…`. Not yet confirmed on real hardware.
    static func blockAddress(_ table: X32InputBlocks.Table, _ block: Int) -> String {
        "/config/routing/\(table.rawValue)/\(X32InputBlocks.blockNames[block])"
    }
}
#endif
