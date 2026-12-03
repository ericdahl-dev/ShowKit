import Foundation
import Testing

@testable import MixerLink

/// Restore records as SoundcheckPlayer stores them today (its `PendingSwitch`, in UserDefaults under
/// "pendingRestore"). Encoded with `JSONEncoder()` from SoundcheckPlayer's type at 32d3ec7 and ShowKit 0.4.0's
/// `USBReturnRouting` and `USBReturnTrims`, on Linux; not taken from a device's UserDefaults.
enum StoredBySoundcheckPlayer {
    /// An X-Air: channels 1, 2, 4 and the aux return switched (3 was on USB already), and two USB trims set to 0 dB.
    static let xAir = Data("""
        {"change":{"auxReturn":true,"channels":{"1":true,"4":true,"2":true}},"host":"192.168.1.1","read":{"auxReturn":false,"channels":{"4":false,"10":false,"14":false,"15":false,"7":false,"9":false,"3":true,"13":false,"12":false,"5":false,"2":false,"16":false,"1":false,"6":false,"8":false,"11":false}},"readTrims":{"auxReturn":0,"channels":{"6":0,"7":4.5,"14":0,"16":0,"10":0,"12":0,"4":0,"13":0,"15":0,"1":-6,"11":0,"8":0,"5":0,"2":0,"3":0,"9":0}},"trimChange":{"channels":{"1":0,"7":0}}}
        """.utf8)

    /// An X32 with inputs 1-16 on AES50 A (banks 4 and 5), switched to the card for a Take on channels 1-12.
    static let x32 = Data("""
        {"change":{"channels":{"6":true,"8":true,"1":true,"9":true,"14":true,"15":true,"13":true,"11":true,"12":true,"2":true,"5":true,"3":true,"4":true,"10":true,"16":true,"7":true},"inputBlocks":{"table":"IN","banks":{"0":16,"1":17}}},"readTrims":{"channels":{}},"read":{"channels":{"32":false,"19":false,"6":false,"3":false,"30":false,"11":false,"17":false,"24":false,"7":false,"2":false,"27":false,"10":false,"31":false,"28":false,"23":false,"18":false,"4":false,"15":false,"12":false,"14":false,"29":false,"1":false,"13":false,"16":false,"21":false,"20":false,"22":false,"25":false,"8":false,"9":false,"26":false,"5":false},"inputBlocks":{"table":"IN","banks":{"0":4,"3":3,"2":2,"1":5}}},"trimChange":{"channels":{}},"host":"10.0.0.5"}
        """.utf8)

    /// As saved before SoundcheckPlayer #76: no trims at all, and no X32 blocks.
    static let beforeTrims = Data("""
        {"read":{"channels":{"15":false,"11":false,"5":false,"7":false,"1":false,"14":false,"12":false,"8":false,"9":false,"2":false,"10":false,"13":false,"4":false,"16":false,"3":true,"6":false},"auxReturn":false},"change":{"channels":{"2":true,"1":true}},"host":"192.168.1.1"}
        """.utf8)
}

/// Restore records as SoundcheckPlayer stores them since its #136 (at 77b642c), which added `unconfirmed`: the inputs
/// of the switch the Mixer hasn't read back. Encoded the same way as the ones above, on Linux, not taken from a device.
enum StoredSinceConfirmed {
    /// An X-Air switch of channels 1-4 and the aux return, as stored before the write: none of it confirmed yet.
    static let xAirBeforeWrite = Data("""
        {"read":{"channels":{"1":false,"12":false,"6":false,"4":false,"14":false,"9":false,"8":false,"16":false,"7":false,"3":false,"10":false,"13":false,"15":false,"11":false,"5":false,"2":false},"auxReturn":false},"host":"192.168.1.1","change":{"channels":{"1":true,"2":true,"3":true,"4":true},"auxReturn":true},"trimChange":{"channels":{}},"readTrims":{"channels":{}},"unconfirmed":{"channels":{"2":true,"1":true,"3":true,"4":true},"auxReturn":true}}
        """.utf8)

    /// The same switch as stored after a read-back that didn't show channel 3 or the aux return on USB.
    static let xAirAfterReadBack = Data("""
        {"read":{"auxReturn":false,"channels":{"14":false,"7":false,"16":false,"5":false,"6":false,"15":false,"1":false,"3":false,"13":false,"9":false,"12":false,"11":false,"4":false,"2":false,"8":false,"10":false}},"host":"192.168.1.1","trimChange":{"channels":{}},"change":{"auxReturn":true,"channels":{"2":true,"4":true,"1":true,"3":true}},"readTrims":{"channels":{}},"unconfirmed":{"auxReturn":true,"channels":{"3":true}}}
        """.utf8)

    /// An X32 switch of inputs 1-16 whose block 9-16 didn't read back: its 8 inputs are unconfirmed.
    static let x32AfterReadBack = Data("""
        {"readTrims":{"channels":{}},"trimChange":{"channels":{}},"change":{"channels":{"5":true,"2":true,"9":true,"10":true,"12":true,"7":true,"13":true,"16":true,"15":true,"8":true,"1":true,"4":true,"14":true,"6":true,"11":true,"3":true},"inputBlocks":{"banks":{"0":16,"1":17},"table":"IN"}},"read":{"channels":{"1":false,"12":false,"24":false,"10":false,"21":false,"3":false,"27":false,"13":false,"32":false,"22":false,"8":false,"17":false,"16":false,"14":false,"11":false,"15":false,"23":false,"7":false,"4":false,"30":false,"19":false,"6":false,"29":false,"9":false,"26":false,"25":false,"20":false,"28":false,"18":false,"31":false,"5":false,"2":false},"inputBlocks":{"banks":{"1":5,"3":3,"0":4,"2":2},"table":"IN"}},"unconfirmed":{"channels":{"16":true,"12":true,"11":true,"15":true,"13":true,"9":true,"14":true,"10":true}},"host":"10.0.0.5"}
        """.utf8)
}

private let onPreamps = USBReturnRouting(channels: Dictionary(uniqueKeysWithValues: (1...16).map { ($0, false) }), auxReturn: false)

private func x32Read(_ banks: [Int], table: X32InputBlocks.Table = .record) -> USBReturnRouting {
    let blocks = X32InputBlocks(table: table, banks: Dictionary(uniqueKeysWithValues: banks.enumerated().map { ($0.offset, $0.element) }))
    return USBReturnRouting(channels: blocks.inputsOnUSB, inputBlocks: blocks)
}

@Suite("The Restore record: what today's SoundcheckPlayer stored still loads (#27)")
struct InputSwitchRecordStoredTests {
    @Test("An X-Air record stored by today's SoundcheckPlayer loads, inputs and trims")
    func xAir() throws {
        let record = try #require(InputSwitchRecord(stored: StoredBySoundcheckPlayer.xAir))
        #expect(record.host == "192.168.1.1")
        #expect(record.change == USBReturnRouting(channels: [1: true, 2: true, 4: true], auxReturn: true))
        #expect(record.read.channels.count == 16)
        #expect(record.read.channels[3] == true && record.read.channels[1] == false && record.read.auxReturn == false)
        #expect(record.readTrims.channels[1] == -6 && record.readTrims.channels[7] == 4.5 && record.readTrims.auxReturn == 0)
        #expect(record.trimChange == USBReturnTrims(channels: [1: 0, 7: 0]))
    }

    @Test("An X32 record stored by today's SoundcheckPlayer loads, blocks and table")
    func x32() throws {
        let record = try #require(InputSwitchRecord(stored: StoredBySoundcheckPlayer.x32))
        #expect(record.host == "10.0.0.5")
        #expect(record.read == x32Read([4, 5, 2, 3]))
        #expect(record.change.inputBlocks == X32InputBlocks(table: .record, banks: [0: 16, 1: 17]))
        #expect(Set(record.change.channels.keys) == Set(1...16))
        #expect(record.readTrims.isEmpty && record.trimChange.isEmpty)
    }

    @Test("A record stored before there were trims loads with none to restore")
    func beforeTrims() throws {
        let record = try #require(InputSwitchRecord(stored: StoredBySoundcheckPlayer.beforeTrims))
        #expect(record.change == USBReturnRouting(channels: [1: true, 2: true]))
        #expect(record.read.channels[3] == true)
        #expect(record.readTrims.isEmpty && record.trimChange.isEmpty)
        #expect(record.read.inputBlocks == nil)
    }

    @Test("What the module stores loads again, under the same six names today's SoundcheckPlayer reads")
    func roundTrip() throws {
        let read = x32Read([4, 5, 2, 3])
        let record = InputSwitchRecord(host: "10.0.0.5", read: read, change: read.switchingOn(usbChannels: Set(1...12)))
        let stored = record.stored()
        #expect(InputSwitchRecord(stored: stored) == record)
        let names = try #require(JSONSerialization.jsonObject(with: stored) as? [String: Any]).keys
        #expect(Set(names) == ["host", "read", "change", "readTrims", "trimChange", "unconfirmed"])
    }

    @Test("Bytes that aren't a record load as nothing")
    func notARecord() {
        #expect(InputSwitchRecord(stored: Data("{}".utf8)) == nil)
        #expect(InputSwitchRecord(stored: Data()) == nil)
    }
}

@Suite("The Restore record: a second switch merges into the first, each input keeping its first read (#27)")
struct InputSwitchRecordMergeTests {
    @Test("With nothing pending, a switch is its own record")
    func nothingPending() {
        let record = InputSwitchRecord(host: "fake", read: onPreamps, change: USBReturnRouting(channels: [1: true]))
        #expect(record.merged(into: nil) == .success(record))
    }

    @Test("Inputs and the aux return changed before keep the read from before the first switch")
    func inputsKeepFirstRead() throws {
        var original = onPreamps
        original.channels[3] = true
        let first = InputSwitchRecord(host: "fake", read: original, change: original.switchingOn(usbChannels: Set(1...4).union([17])))
        var afterFirst = original
        for channel in 1...4 { afterFirst.channels[channel] = true }
        afterFirst.auxReturn = true
        let second = InputSwitchRecord(host: "fake", read: afterFirst, change: USBReturnRouting(channels: [1: false, 5: true], auxReturn: false))
        let merged = try second.merged(into: first).get()
        #expect(merged.change.channels == [1: true, 2: true, 4: true, 5: true], "an input changed before keeps its first change")
        #expect(merged.change.auxReturn == true)
        #expect(merged.read.channels[1] == false && merged.read.channels[2] == false, "not the USB the second switch read")
        #expect(merged.read.auxReturn == false)
        #expect(merged.read.channels[5] == false)
        #expect(merged.sourcesToRestore == USBReturnRouting(channels: [1: false, 2: false, 4: false, 5: false], auxReturn: false))
    }

    @Test("Trims merge the same way, and one not read goes back to 0 dB")
    func trimsKeepFirstRead() throws {
        let first = InputSwitchRecord(host: "fake", readTrims: USBReturnTrims(channels: [1: -6, 2: 3], auxReturn: -18),
                                      trimChange: USBReturnTrims(channels: [1: 0], auxReturn: 0))
        let second = InputSwitchRecord(host: "fake", readTrims: USBReturnTrims(channels: [1: 0, 2: 3], auxReturn: 0),
                                       trimChange: USBReturnTrims(channels: [1: 2, 2: 0, 9: 0]))
        let merged = try second.merged(into: first).get()
        #expect(merged.trimChange == USBReturnTrims(channels: [1: 0, 2: 0, 9: 0], auxReturn: 0))
        #expect(merged.trimsToRestore == USBReturnTrims(channels: [1: -6, 2: 3, 9: 0], auxReturn: -18))
    }

    @Test("X32 blocks in the same table merge, and a block changed before keeps its first read, not the card")
    func blocksMerge() throws {
        let read = x32Read([4, 5, 6, 3])
        let first = InputSwitchRecord(host: "fake", read: read, change: read.switchingOn(usbChannels: Set(1...8)))
        let afterFirst = x32Read([16, 5, 6, 3])
        // A second switch that lists block 1-8 again, as one planned from an old read would.
        let secondChange = USBReturnRouting(
            channels: Dictionary(uniqueKeysWithValues: (1...24).map { ($0, true) }),
            inputBlocks: X32InputBlocks(table: .record, banks: [0: 16, 1: 17, 2: 18]))
        let merged = try InputSwitchRecord(host: "fake", read: afterFirst, change: secondChange).merged(into: first).get()
        #expect(merged.change.inputBlocks == X32InputBlocks(table: .record, banks: [0: 16, 1: 17, 2: 18]))
        #expect(merged.read.inputBlocks?.banks[0] == 4)
        #expect(merged.sourcesToRestore.inputBlocks == X32InputBlocks(table: .record, banks: [0: 4, 1: 5, 2: 6]))
        #expect(Set(merged.sourcesToRestore.channels.keys) == Set(1...24))
    }

    @Test("A second switch that would write the X32's other table is refused: Restore first")
    func otherTableRefused() {
        let read = x32Read([4, 1, 2, 3])
        let first = InputSwitchRecord(host: "fake", read: read, change: read.switchingOn(usbChannels: [1]))
        let playRead = x32Read([0, 1, 2, 3], table: .play)
        let second = InputSwitchRecord(host: "fake", read: playRead, change: playRead.switchingOn(usbChannels: [9]))
        #expect(second.change.inputBlocks?.table == .play)
        #expect(second.merged(into: first) == .failure(.restoreFirst))
    }

    @Test("A switch with blocks is never merged into one without, nor the other way round")
    func shapesNotMerged() {
        let perInput = InputSwitchRecord(host: "fake", read: onPreamps, change: USBReturnRouting(channels: [1: true]))
        let read = x32Read([0, 1, 2, 3])
        let blocks = InputSwitchRecord(host: "fake", read: read, change: read.switchingOn(usbChannels: [1]))
        #expect(blocks.merged(into: perInput) == .failure(.restoreFirst))
        #expect(perInput.merged(into: blocks) == .failure(.restoreFirst))
    }

    @Test("A change of trims only merges into a pending switch of inputs, which stays as it was")
    func trimsIntoInputs() throws {
        let first = InputSwitchRecord(host: "fake", read: onPreamps, change: USBReturnRouting(channels: [1: true]))
        let trims = InputSwitchRecord(host: "fake", readTrims: USBReturnTrims(channels: [1: -6]), trimChange: USBReturnTrims(channels: [1: 0]))
        let merged = try trims.merged(into: first).get()
        #expect(merged.change == first.change && merged.read.channels[1] == false)
        #expect(merged.trimChange == USBReturnTrims(channels: [1: 0]))
    }

    @Test("A switch on another Mixer than the one with a Restore pending is refused, naming that Mixer")
    func otherMixerRefused() {
        let first = InputSwitchRecord(host: "10.0.0.1", read: onPreamps, change: USBReturnRouting(channels: [1: true]))
        let second = InputSwitchRecord(host: "10.0.0.2", read: onPreamps, change: USBReturnRouting(channels: [5: true]))
        #expect(second.merged(into: first) == .failure(.otherMixerPending("10.0.0.1")))
    }
}

@Suite("The Restore record: its stored bytes")
struct InputSwitchRecordBytesTests {
    @Test("The same record always gives the same bytes, so a store can be compared")
    func sameBytes() {
        let read = x32Read([4, 5, 2, 3])
        let record = InputSwitchRecord(host: "10.0.0.5", read: read, change: read.switchingOn(usbChannels: Set(1...28)))
        #expect((1...20).allSatisfy { _ in record.stored() == record.stored() })
    }
}

@Suite("The Restore record: what the Mixer confirmed (SoundcheckPlayer #124, #136)")
struct InputSwitchRecordConfirmedTests {
    @Test("A record stored before there was 'unconfirmed' loads as it was shown then: all of its switch on USB")
    func olderRecordsAreAllConfirmed() throws {
        let xAir = try #require(InputSwitchRecord(stored: StoredBySoundcheckPlayer.xAir))
        #expect(xAir.unconfirmed.isEmpty)
        #expect(xAir.confirmedUSBChannels == [1, 2, 4, 17, 18], "the aux return is USB Channels 17-18")
        #expect(!xAir.hasUnconfirmedUSB)
        let x32 = try #require(InputSwitchRecord(stored: StoredBySoundcheckPlayer.x32))
        #expect(x32.confirmedUSBChannels == Array(1...16) && !x32.hasUnconfirmedUSB)
        let beforeTrims = try #require(InputSwitchRecord(stored: StoredBySoundcheckPlayer.beforeTrims))
        #expect(beforeTrims.confirmedUSBChannels == [1, 2] && !beforeTrims.hasUnconfirmedUSB)
    }

    @Test("A record stored before the write, by today's SoundcheckPlayer, claims nothing on USB")
    func storedBeforeWrite() throws {
        let record = try #require(InputSwitchRecord(stored: StoredSinceConfirmed.xAirBeforeWrite))
        #expect(record.change == USBReturnRouting(channels: [1: true, 2: true, 3: true, 4: true], auxReturn: true))
        #expect(record.unconfirmed == record.change)
        #expect(record.confirmedUSBChannels == [])
        #expect(record.hasUnconfirmedUSB)
    }

    @Test("A record stored after the read-back names only what the Mixer confirmed")
    func storedAfterReadBack() throws {
        let xAir = try #require(InputSwitchRecord(stored: StoredSinceConfirmed.xAirAfterReadBack))
        #expect(xAir.unconfirmed == USBReturnRouting(channels: [3: true], auxReturn: true))
        #expect(xAir.confirmedUSBChannels == [1, 2, 4])
        #expect(xAir.hasUnconfirmedUSB)
        let x32 = try #require(InputSwitchRecord(stored: StoredSinceConfirmed.x32AfterReadBack))
        #expect(x32.confirmedUSBChannels == Array(1...8))
        #expect(Set(x32.unconfirmed.channels.keys) == Set(9...16))
        #expect(x32.change.inputBlocks == X32InputBlocks(table: .record, banks: [0: 16, 1: 17]))
        // Restore doesn't read what is unconfirmed: it puts back all of the change.
        #expect(x32.sourcesToRestore.inputBlocks == X32InputBlocks(table: .record, banks: [0: 4, 1: 5]))
    }

    @Test("What is unconfirmed is stored and loads again")
    func roundTrip() {
        let record = InputSwitchRecord(stored: StoredSinceConfirmed.xAirAfterReadBack)
        #expect(record.flatMap { InputSwitchRecord(stored: $0.stored()) } == record)
        #expect(record?.unconfirmed.isEmpty == false)
    }

    @Test("A merge keeps what the earlier switch left unconfirmed")
    func mergeKeepsUnconfirmed() throws {
        let earlier = try #require(InputSwitchRecord(stored: StoredSinceConfirmed.xAirAfterReadBack))
        let second = InputSwitchRecord(host: "192.168.1.1", read: onPreamps, change: USBReturnRouting(channels: [5: true]))
        let merged = try second.merged(into: earlier).get()
        #expect(merged.unconfirmed == USBReturnRouting(channels: [3: true], auxReturn: true))
        #expect(merged.confirmedUSBChannels == [1, 2, 4, 5])
    }

    @Test("Inputs put back on their preamps are never named as on USB")
    func onlyInputsPutOnUSB() {
        let record = InputSwitchRecord(host: "fake", read: onPreamps, change: USBReturnRouting(channels: [1: true, 2: false], auxReturn: false))
        #expect(record.confirmedUSBChannels == [1])
    }
}
