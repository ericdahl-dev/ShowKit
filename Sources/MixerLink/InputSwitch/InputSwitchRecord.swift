import Foundation

/// The Restore record (#27): what a switch changed on the Mixer and what was read before it, kept until the inputs
/// are put back. The Input Switch module makes it, merges a second switch into it and replays it; an app only stores
/// its bytes (`stored()`) and hands them back (`init(stored:)`), so a Restore is still offered after a crash.
///
/// The stored form is the one SoundcheckPlayer has saved since its #8 (its `PendingSwitch`): JSON with `host`, `read`,
/// `change`, since its #76 `readTrims` and `trimChange`, and since its #136 `unconfirmed`. A record saved by any of
/// those versions loads here unchanged.
public struct InputSwitchRecord: Codable, Equatable, Sendable {
    /// Why a second switch wasn't merged into the record still pending. Nothing was saved or sent.
    public enum Refusal: Error, Equatable, Sendable {
        /// The pending record is for the Mixer at this other address (SoundcheckPlayer #64): a switch merged under it
        /// would never be restored on its own Mixer.
        case otherMixerPending(String)
        /// The pending record can't take this switch in (SoundcheckPlayer #104, #120): on an X32 or M32 the earlier
        /// switch wrote the other table of input blocks (the Record/Play switch was moved since), or one of the two
        /// has blocks and the other none. Restore first.
        case restoreFirst
    }

    /// The address of the Mixer that was switched.
    public internal(set) var host: String
    /// What the inputs took before the first switch: only the inputs `change` lists matter.
    public internal(set) var read: USBReturnRouting
    /// What was written. Its `summary` names the inputs for the operator.
    public internal(set) var change: USBReturnRouting
    /// The USB trims as read before they were changed, and what was changed (SoundcheckPlayer #76).
    public internal(set) var readTrims: USBReturnTrims
    public internal(set) var trimChange: USBReturnTrims
    /// The inputs of `change` the Mixer hasn't read back as written (SoundcheckPlayer #124, #136), by channel and the
    /// aux return; an X32's block is here as its 8 inputs. All of a switch when it is stored, before the write, so
    /// after a crash nothing is said to be on USB that the Mixer didn't confirm. Restore doesn't read this: it puts
    /// back all of `change`.
    public internal(set) var unconfirmed = USBReturnRouting()

    init(host: String, read: USBReturnRouting = USBReturnRouting(), change: USBReturnRouting = USBReturnRouting(),
         readTrims: USBReturnTrims = USBReturnTrims(), trimChange: USBReturnTrims = USBReturnTrims()) {
        self.host = host
        self.read = read
        self.change = change
        self.readTrims = readTrims
        self.trimChange = trimChange
    }

    /// A record saved before there were trims has none: it loads with none to restore.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        host = try container.decode(String.self, forKey: .host)
        read = try container.decode(USBReturnRouting.self, forKey: .read)
        change = try container.decode(USBReturnRouting.self, forKey: .change)
        readTrims = try container.decodeIfPresent(USBReturnTrims.self, forKey: .readTrims) ?? USBReturnTrims()
        trimChange = try container.decodeIfPresent(USBReturnTrims.self, forKey: .trimChange) ?? USBReturnTrims()
        // A record stored before there was `unconfirmed` loads as it was shown then: all of its switch on USB.
        unconfirmed = try container.decodeIfPresent(USBReturnRouting.self, forKey: .unconfirmed) ?? USBReturnRouting()
    }

    /// The record from the bytes an app stored; nil when they aren't one.
    public init?(stored: Data) {
        guard let record = try? JSONDecoder().decode(InputSwitchRecord.self, from: stored) else { return nil }
        self = record
    }

    /// The bytes for an app to store: the same record always gives the same bytes.
    public func stored() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        // A record holds only strings, numbers and booleans under string keys, which always encode.
        return (try? encoder.encode(self)) ?? Data()
    }

    /// The USB Channels the Mixer read back on USB, in order, for an app to name (SoundcheckPlayer #124): `change`'s
    /// inputs put on USB, less the unconfirmed ones. An aux return is the two USB Channels after an X-Air's 16
    /// inputs, 17 and 18.
    public var confirmedUSBChannels: [Int] {
        let channels = change.channels.filter { $0.value && unconfirmed.channels[$0.key] == nil }.keys.sorted()
        return channels + (change.auxReturn == true && unconfirmed.auxReturn == nil ? [17, 18] : [])
    }

    /// Whether an input was to go on USB and the Mixer hasn't read it back there.
    public var hasUnconfirmedUSB: Bool {
        unconfirmed.channels.values.contains(true) || unconfirmed.auxReturn == true
    }

    /// Notes how the Mixer read back `written`: its inputs in `off` are unconfirmed, its others confirmed.
    mutating func note(_ written: USBReturnRouting, off: USBReturnRouting) {
        for number in written.channels.keys { unconfirmed.channels[number] = off.channels[number] }
        if written.auxReturn != nil { unconfirmed.auxReturn = off.auxReturn }
    }

    /// Whether nothing was changed, so there is nothing to put back.
    public var isEmpty: Bool { change.isEmpty && trimChange.isEmpty }

    /// This switch merged into `earlier`, the record still pending: one Restore then puts back what was there before
    /// both (SoundcheckPlayer #60). An input, block or trim `earlier` changed keeps `earlier`'s read and change.
    ///
    /// Two switches of inputs merge only when both are input by input (an X-Air), or both wrote the same table of X32
    /// blocks. Otherwise it is refused and `earlier` stays as it is, so its Restore still puts back what it read.
    func merged(into earlier: InputSwitchRecord?) -> Result<InputSwitchRecord, Refusal> {
        guard let earlier else { return .success(self) }
        guard earlier.host == host else { return .failure(.otherMixerPending(earlier.host)) }
        if !earlier.change.isEmpty, !change.isEmpty, earlier.change.inputBlocks?.table != change.inputBlocks?.table {
            return .failure(.restoreFirst)
        }
        var merged = self
        merged.unconfirmed = earlier.unconfirmed
        if let was = earlier.change.inputBlocks {
            var changed = merged.change.inputBlocks ?? X32InputBlocks(table: was.table, banks: [:])
            var read = merged.read.inputBlocks ?? X32InputBlocks(table: was.table, banks: [:])
            for (block, bank) in was.banks {
                changed.banks[block] = bank
                read.banks[block] = earlier.read.inputBlocks?.banks[block]
            }
            merged.change.inputBlocks = changed
            merged.read.inputBlocks = read
        }
        for (number, on) in earlier.change.channels {
            merged.change.channels[number] = on
            merged.read.channels[number] = earlier.read.channels[number]
        }
        if let aux = earlier.change.auxReturn {
            merged.change.auxReturn = aux
            merged.read.auxReturn = earlier.read.auxReturn
        }
        for (number, db) in earlier.trimChange.channels {
            merged.trimChange.channels[number] = db
            merged.readTrims.channels[number] = earlier.readTrims.channels[number]
        }
        if let aux = earlier.trimChange.auxReturn {
            merged.trimChange.auxReturn = aux
            merged.readTrims.auxReturn = earlier.readTrims.auxReturn
        }
        return .success(merged)
    }

    /// The writes that put the inputs back: each one `change` touched, as it was read (`USBReturnRouting.restoring`).
    var sourcesToRestore: USBReturnRouting { read.restoring(change) }

    /// The writes that put the trims back: each one `trimChange` touched, as it was read, or 0 dB when it wasn't.
    var trimsToRestore: USBReturnTrims {
        var restore = USBReturnTrims()
        for channel in trimChange.channels.keys { restore.channels[channel] = readTrims.channels[channel] ?? 0 }
        if trimChange.auxReturn != nil { restore.auxReturn = readTrims.auxReturn ?? 0 }
        return restore
    }
}
