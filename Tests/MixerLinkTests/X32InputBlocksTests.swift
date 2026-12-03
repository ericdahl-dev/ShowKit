import Foundation
import MixerLink
import Testing

/// Switching an X32's or M32's inputs to the card for a virtual soundcheck, by blocks of 8, and putting back the banks
/// that were there (SoundcheckPlayer #104). The routing model only: nothing here talks to a Mixer. Bank numbers are
/// those of Maillot's X32 emulator; not yet confirmed on real hardware.
@Suite("X32 input blocks")
struct X32InputBlocksTests {
    /// A desk as read: every input on its own local preamp, the X32's default.
    static func read(_ banks: [Int] = [0, 1, 2, 3], table: X32InputBlocks.Table = .record) -> USBReturnRouting {
        let blocks = X32InputBlocks(table: table, banks: Dictionary(uniqueKeysWithValues: banks.enumerated().map { ($0.offset, $0.element) }))
        return USBReturnRouting(channels: blocks.inputsOnUSB, inputBlocks: blocks)
    }

    @Test("Inputs 1-8 are block 0 … 25-32 block 3, and no other number is an input")
    func blocks() {
        #expect(X32InputBlocks.block(ofInput: 1) == 0)
        #expect(X32InputBlocks.block(ofInput: 8) == 0)
        #expect(X32InputBlocks.block(ofInput: 9) == 1)
        #expect(X32InputBlocks.block(ofInput: 32) == 3)
        #expect(X32InputBlocks.block(ofInput: 0) == nil)
        #expect(X32InputBlocks.block(ofInput: 33) == nil)
        #expect(X32InputBlocks.inputs(ofBlock: 1) == 9...16)
        #expect(X32InputBlocks.cardBank(ofBlock: 0) == 16, "CARD1-8")
        #expect(X32InputBlocks.cardBank(ofBlock: 3) == 19, "CARD25-32")
    }

    @Test("An input is on USB only when its block takes the card block of the same numbers")
    func inputsOnUSB() {
        let onUSB = X32InputBlocks(table: .record, banks: [0: 16, 1: 1, 2: 16, 3: 4]).inputsOnUSB
        #expect(onUSB.count == 32)
        #expect(onUSB[1] == true && onUSB[8] == true, "inputs 1-8 take CARD1-8")
        #expect(onUSB[9] == false, "local inputs")
        #expect(onUSB[17] == false, "CARD1-8 on inputs 17-24: the card, but USB Channel 17 doesn't arrive on input 17")
        #expect(onUSB[25] == false, "AES50 A")
    }

    @Test("Switching goes by block of 8: USB Channels 1-12 switch inputs 1-16, and say so")
    func switchingOn() {
        let change = Self.read().switchingOn(usbChannels: Set(1...12))
        #expect(change.inputBlocks == X32InputBlocks(table: .record, banks: [0: 16, 1: 17]))
        #expect(change.channels == Dictionary(uniqueKeysWithValues: (1...16).map { ($0, true) }), "13-16 switch too")
        #expect(change.auxReturn == nil)
        #expect(change.summary == "Channels 1-16")
    }

    @Test("A block on the card already is left alone, and USB Channels the X32 doesn't have are ignored")
    func switchesOnlyWhatIsNeeded() {
        let read = Self.read([16, 1, 2, 3])
        #expect(read.switchingOn(usbChannels: [1, 2, 3]).isEmpty)
        #expect(read.switchingOn(usbChannels: [3, 20]).inputBlocks == X32InputBlocks(table: .record, banks: [2: 18]))
        #expect(read.switchingOn(usbChannels: [33, 40]).isEmpty)
    }

    @Test("With the desk's switch on Play, the Play table is the one switched")
    func playTable() {
        let change = Self.read([16, 17, 0, 1], table: .play).switchingOn(usbChannels: [17])
        #expect(change.inputBlocks == X32InputBlocks(table: .play, banks: [2: 18]))
    }

    @Test("Restoring puts back the exact banks that were read, not the desk's defaults")
    func restoring() {
        let read = Self.read([4, 5, 2, 3])   // a stage box on AES50 A for inputs 1-16
        let change = read.switchingOn(usbChannels: Set(1...12))
        let restore = read.restoring(change)
        #expect(restore.inputBlocks == X32InputBlocks(table: .record, banks: [0: 4, 1: 5]))
        #expect(restore.channels == Dictionary(uniqueKeysWithValues: (1...16).map { ($0, false) }))
    }

    @Test("A block that wasn't read goes back to its local inputs, in the table the switch wrote")
    func restoringUnread() {
        let change = USBReturnRouting(inputBlocks: X32InputBlocks(table: .play, banks: [1: 17]))
        #expect(USBReturnRouting().restoring(change).inputBlocks == X32InputBlocks(table: .play, banks: [1: 1]))
    }

    @Test("A write is confirmed only when the Mixer reads back the same bank in the same table")
    func unconfirmed() {
        let read = Self.read([4, 5, 2, 3])
        let change = read.switchingOn(usbChannels: Set(1...12))
        #expect(change.unconfirmed(in: Self.read([16, 17, 2, 3])).isEmpty)

        let half = change.unconfirmed(in: Self.read([16, 5, 2, 3]))
        #expect(half.inputBlocks == X32InputBlocks(table: .record, banks: [1: 17]))
        #expect(half.summary == "Channels 9-16")

        // Restored to AES50 A, but the desk reads local inputs: neither is the card, and it still isn't back.
        let restore = read.restoring(change)
        let wrongBank = restore.unconfirmed(in: Self.read([4, 1, 2, 3]))
        #expect(wrongBank.inputBlocks == X32InputBlocks(table: .record, banks: [1: 5]))
        #expect(Set(wrongBank.channels.keys) == Set(9...16))

        #expect(change.unconfirmed(in: Self.read([16, 17, 2, 3], table: .play)).inputBlocks == change.inputBlocks,
                "the other table's blocks confirm nothing")
        #expect(change.unconfirmed(in: USBReturnRouting()) == change, "an X-Air's read-back confirms nothing")
    }

    @Test("An X-Air routing is confirmed input by input, as before")
    func unconfirmedXAir() {
        let wanted = USBReturnRouting(channels: [1: true, 2: true], auxReturn: true)
        #expect(wanted.unconfirmed(in: USBReturnRouting(channels: [1: true, 2: true, 3: false], auxReturn: true)).isEmpty)
        #expect(wanted.unconfirmed(in: USBReturnRouting(channels: [1: true, 2: false], auxReturn: false))
            == USBReturnRouting(channels: [2: true], auxReturn: true))
    }

    @Test("An X-Air routing still switches input by input")
    func xAirUnchanged() {
        let read = USBReturnRouting(channels: [1: false, 2: true], auxReturn: false)
        #expect(read.switchingOn(usbChannels: [1, 2]) == USBReturnRouting(channels: [1: true]))
        #expect(read.switchingOn(usbChannels: [1, 2]).inputBlocks == nil)
    }

    @Test("What was changed survives being saved and read back, for a restore after a crash")
    func codable() throws {
        let change = Self.read([4, 5, 2, 3]).switchingOn(usbChannels: Set(1...12))
        #expect(try JSONDecoder().decode(USBReturnRouting.self, from: JSONEncoder().encode(change)) == change)
    }

    @Test("A switch saved before the X32 was supported still loads, with no blocks")
    func decodesOlderSave() throws {
        let saved = try JSONEncoder().encode(Older(channels: [1: true, 16: false], auxReturn: true))
        let loaded = try JSONDecoder().decode(USBReturnRouting.self, from: saved)
        #expect(loaded == USBReturnRouting(channels: [1: true, 16: false], auxReturn: true))
        #expect(loaded.inputBlocks == nil)
    }

    /// `USBReturnRouting` as it was saved before `inputBlocks`.
    private struct Older: Encodable {
        var channels: [Int: Bool]
        var auxReturn: Bool?
    }
}
