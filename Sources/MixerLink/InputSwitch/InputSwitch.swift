import Foundation
import Observation

/// Where an app keeps the Restore record's bytes between launches (#27): UserDefaults in an app, memory in tests.
/// The app stores and returns the bytes as they are; only the Input Switch module reads them.
@MainActor
public protocol InputSwitchStore {
    func load() -> Data?
    func save(_ record: Data)
    func clear()
}

/// The Restore record's bytes in memory, for tests.
@MainActor
public final class InMemoryInputSwitchStore: InputSwitchStore {
    public var stored: Data?
    public init(_ stored: Data? = nil) { self.stored = stored }
    public func load() -> Data? { stored }
    public func save(_ record: Data) { stored = record }
    public func clear() { stored = nil }
}

/// What reading the Mixer before playback found.
public enum InputSwitchPlan: Equatable, Sendable {
    /// No Mixer address yet: nothing was sent.
    case notSetUp
    /// The Mixer couldn't be read, and why.
    case unreachable(InputSwitchProblem)
    /// Every input the Take needs is on USB already.
    case nothingToSwitch
    /// The switch to make once the operator agrees: `change` is what would be written (on an X32 or M32, every input
    /// of each block that switches), `read` what is there now. Hand it to `InputSwitch.apply`.
    case switchNeeded(InputSwitchRecord)
    /// A Restore is still pending on the Mixer at this other address: nothing was read or sent.
    case otherMixerPending(String)
    /// The Mixer switches its inputs in blocks (an X32 or M32) and the app hasn't said it offers that
    /// (`InputSwitch.switchesBlocks`): nothing was sent after the read.
    case blocksNotOffered
}

/// How a switch or a Restore went, from reading the Mixer again after writing. OSC over UDP never says whether a write
/// arrived, so only a read-back can.
public enum InputSwitchResult: Equatable, Sendable {
    /// The Mixer reads back exactly what was written.
    case confirmed
    /// The Mixer answered, but these inputs don't read back as written.
    case notConfirmed(USBReturnRouting)
    /// The Mixer didn't answer the read-back, and why: nothing is known about the write.
    case unreachable(InputSwitchProblem)
    /// The Mixer answered, but these USB trims don't read back as written.
    case trimsNotConfirmed(USBReturnTrims)
    /// Refused: a Restore is still pending on the Mixer at this other address, so nothing was stored or sent.
    case otherMixerPending(String)
    /// Refused: a Restore is still pending that this switch can't be merged into (`InputSwitchRecord.Refusal`), so
    /// nothing was stored or sent. Restore first.
    case restoreFirst
    /// Refused: this Mixer switches its inputs in blocks (an X32 or M32), so one input can't be set by itself. Nothing
    /// was stored or sent.
    case blocksOnly
    /// Refused: this Mixer has no USB trims (an X32 or M32). Nothing was asked for, stored or sent (#40).
    case noTrims
}

/// Switching a Mixer's inputs to USB for a virtual soundcheck and putting them back (#27): read what the inputs take,
/// say what a switch would change (on an X32 or M32, whole blocks of 8), write it, read the Mixer again to confirm,
/// and Restore. One module for every family that can do it; the drivers are adapters under its seam
/// (`InputSwitchMixer`).
///
/// The Restore record is stored before anything is written, so a Restore is offered after playback and at the next
/// launch, even after a crash. It is stored with the whole switch unconfirmed, and again after the read-back, so
/// `pending.confirmedUSBChannels` names only what the Mixer confirmed. It is cleared only when the Mixer reads back as it was, or when the operator says
/// they put the inputs back themselves (`forget()`).
///
/// It says what happened and never words it: each app does that. Checked against `InMemoryMixer` only. An XR18 is the
/// only Mixer the drivers under it have run on; nothing about the X32 or M32 is confirmed on real hardware.
@MainActor
@Observable
public final class InputSwitch {
    /// The Mixer's address; nil until it's set up, and nothing is sent until then.
    public var host: String?
    /// What the last switch changed, until it's restored. Loaded from the store, so it survives a crash.
    public private(set) var pending: InputSwitchRecord?
    /// Why the last Restore didn't go through: `unreachable`, `notConfirmed` or `trimsNotConfirmed`. Nil once one does.
    public private(set) var restoreProblem: InputSwitchResult?

    /// Whether the app offers switching a Mixer's inputs in blocks (an X32 or M32). Off until the app says so, from
    /// its own availability rule. It never holds back a Restore.
    @ObservationIgnored public var switchesBlocks = false

    private let store: any InputSwitchStore
    private let attempts: Int
    private let pause: Duration
    private let makeMixer: (String, Bool) -> any InputSwitchMixer

    /// `mixer` makes the adapter for the Mixer at an address, once for each plan, switch or Restore. A write is read
    /// back up to `attempts` times, `pause` apart, until it matches.
    public convenience init(host: String?, store: any InputSwitchStore, attempts: Int = 3, pause: Duration = .milliseconds(150),
                            mixer: @escaping (String) -> any InputSwitchMixer) {
        self.init(host: host, store: store, attempts: attempts, pause: pause, mixerAsking: { host, _ in mixer(host) })
    }

    /// As above, with `mixerAsking` also told whether a Mixer that switches in blocks may be asked for
    /// (`asksForBlocks`), which is how the adapter for a real Mixer chooses the families it asks.
    init(host: String?, store: any InputSwitchStore, attempts: Int = 3, pause: Duration = .milliseconds(150),
         mixerAsking: @escaping (String, Bool) -> any InputSwitchMixer) {
        self.host = host
        self.store = store
        self.attempts = attempts
        self.pause = pause
        makeMixer = mixerAsking
        pending = store.load().flatMap(InputSwitchRecord.init(stored:))
    }

    /// Whether a Mixer that switches in blocks may be asked for: where the app offers that, and, offered or not, while
    /// a record with blocks waits for its Restore, so an update of the app can't leave it without one.
    private var asksForBlocks: Bool {
        switchesBlocks || pending?.change.inputBlocks != nil
    }

    private func mixer(_ host: String) -> any InputSwitchMixer {
        makeMixer(host, asksForBlocks)
    }

    /// The address of a different Mixer than `host` with a Restore still pending. A switch here would be merged under
    /// that address and never restored, so none is made until that Mixer is restored or forgotten.
    public var otherMixerPending: String? {
        guard let pending, pending.host != host else { return nil }
        return pending.host
    }

    /// Reads the Mixer and works out what switching `usbChannels` to USB would change. Writes nothing. With a Restore
    /// pending on a different Mixer, reads nothing either.
    public func plan(usbChannels: Set<Int>) async -> InputSwitchPlan {
        guard let host else { return .notSetUp }
        if let other = otherMixerPending { return .otherMixerPending(other) }
        let read: USBReturnRouting
        do throws(InputSwitchProblem) {
            read = try await mixer(host).usbReturns()
        } catch {
            return .unreachable(error)
        }
        let change = read.switchingOn(usbChannels: usbChannels)
        guard !change.isEmpty else { return .nothingToSwitch }
        guard change.inputBlocks == nil || switchesBlocks else { return .blocksNotOffered }
        return .switchNeeded(InputSwitchRecord(host: host, read: read, change: change))
    }

    /// Stores the record, then switches, then reads the Mixer back. Only after the operator agreed.
    ///
    /// A switch while a Restore is pending merges into it, so one Restore puts back what was there before both. One
    /// that can't be merged is refused, storing and sending nothing: a switch for another Mixer, or one the pending
    /// record can't take in (`InputSwitchRecord.Refusal`).
    public func apply(_ record: InputSwitchRecord) async -> InputSwitchResult {
        await apply(record, on: nil)
    }

    /// `mixer` is the adapter already asked for this change, so the Mixer isn't found a second time.
    private func apply(_ record: InputSwitchRecord, on mixer: (any InputSwitchMixer)?) async -> InputSwitchResult {
        let merged: InputSwitchRecord
        switch record.merged(into: pending) {
        case .success(let record): merged = record
        case .failure(.otherMixerPending(let other)): return .otherMixerPending(other)
        case .failure(.restoreFirst): return .restoreFirst
        }
        // Stored before the write, with none of this switch confirmed yet.
        var unwritten = merged
        unwritten.note(record.change, off: record.change)
        store.save(unwritten.stored())
        pending = unwritten
        restoreProblem = nil
        let mixer = mixer ?? self.mixer(record.host)
        var result = InputSwitchResult.confirmed
        if !record.change.isEmpty {
            result = await write(record.change, to: mixer)
            // What the Mixer read back, stored again so an app names only that. No answer confirms nothing, and
            // neither does a record restored or forgotten while the Mixer was written.
            let off: USBReturnRouting? = switch result {
            case .confirmed: USBReturnRouting()
            case .notConfirmed(let missing): missing
            default: nil
            }
            if let off, var readBack = pending {
                readBack.note(record.change, off: off)
                store.save(readBack.stored())
                pending = readBack
            }
        }
        if result == .confirmed, !record.trimChange.isEmpty { result = await write(trims: record.trimChange, to: mixer) }
        return result
    }

    /// Puts back what the pending record changed, exactly as it was read: the inputs, then the trims. Nil when nothing
    /// is pending. The record is cleared only when the Mixer reads back as it was.
    public func restore() async -> InputSwitchResult? {
        guard let pending else { return nil }
        let mixer = mixer(pending.host)
        var result = InputSwitchResult.confirmed
        if !pending.change.isEmpty { result = await write(pending.sourcesToRestore, to: mixer) }
        if result == .confirmed, !pending.trimChange.isEmpty { result = await write(trims: pending.trimsToRestore, to: mixer) }
        if result == .confirmed {
            forget()
        } else {
            restoreProblem = result
        }
        return result
    }

    /// What the Mixer at `host` can do: how many inputs, an aux return or none, USB trims or none, and whether its
    /// inputs switch one by one or in blocks. A sheet and its wording read this, never the family, and never learn a
    /// fact from a thrown error (#40). Nil when no Mixer is set up; a failure when it didn't answer, with why.
    public func capabilities() async -> Result<InputSwitchCapabilities, InputSwitchProblem>? {
        guard let host else { return nil }
        return await capabilities(of: mixer(host))
    }

    /// From a Mixer sheet: puts the inputs `wanted` lists on USB (true) or their preamps (false). Reads first, stores
    /// what changes, then writes and confirms. Nil when no Mixer is set up; `blocksOnly` on a Mixer that can't set one
    /// input by itself.
    public func setSources(_ wanted: USBReturnRouting) async -> InputSwitchResult? {
        await changeSources { _ in wanted }
    }

    /// From a Mixer sheet: every input the Mixer has on USB, or every one on its preamp ("All to USB", "All to AD").
    public func setAllSources(onUSB: Bool) async -> InputSwitchResult? {
        await changeSources { $0.allInputs(onUSB: onUSB) }
    }

    private func changeSources(_ asked: (InputSwitchCapabilities) -> USBReturnRouting) async -> InputSwitchResult? {
        guard let host else { return nil }
        if let other = otherMixerPending { return .otherMixerPending(other) }
        let mixer = mixer(host)
        let wanted: USBReturnRouting
        switch await capabilities(of: mixer) {
        case .failure(let problem): return .unreachable(problem)
        case .success(let capabilities):
            guard capabilities.switching == .perInput else { return .blocksOnly }
            wanted = asked(capabilities)
        }
        let read: USBReturnRouting
        do throws(InputSwitchProblem) {
            read = try await mixer.usbReturns()
        } catch {
            return .unreachable(error)
        }
        var change = USBReturnRouting()
        for (channel, on) in wanted.channels where read.channels[channel] != on { change.channels[channel] = on }
        if let aux = wanted.auxReturn, read.auxReturn != aux { change.auxReturn = aux }
        guard !change.isEmpty else { return .confirmed }
        return await apply(InputSwitchRecord(host: host, read: read, change: change), on: mixer)
    }

    /// From a Mixer sheet: sets every USB trim that isn't 0 dB to 0 dB, stored first for Restore. Only the USB trims.
    /// Nil when no Mixer is set up; `noTrims` on a Mixer that has none, which is known before any trim is asked for.
    public func setAllUSBTrimsToZero() async -> InputSwitchResult? {
        guard let host else { return nil }
        if let other = otherMixerPending { return .otherMixerPending(other) }
        let mixer = mixer(host)
        switch await capabilities(of: mixer) {
        case .failure(let problem): return .unreachable(problem)
        case .success(let capabilities): guard capabilities.hasTrims else { return .noTrims }
        }
        let read: USBReturnTrims
        do throws(InputSwitchProblem) {
            read = try await mixer.usbTrims()
        } catch {
            return .unreachable(error)
        }
        var change = USBReturnTrims()
        for (channel, db) in read.channels where db != 0 { change.channels[channel] = 0 }
        if let aux = read.auxReturn, aux != 0 { change.auxReturn = 0 }
        guard !change.isEmpty else { return .confirmed }
        return await apply(InputSwitchRecord(host: host, readTrims: read, trimChange: change), on: mixer)
    }

    private func capabilities(of mixer: any InputSwitchMixer) async -> Result<InputSwitchCapabilities, InputSwitchProblem> {
        do throws(InputSwitchProblem) {
            return .success(try await mixer.capabilities())
        } catch {
            return .failure(error)
        }
    }

    /// Forgets the pending record without sending anything: the operator put the inputs back themselves.
    public func forget() {
        store.clear()
        pending = nil
        restoreProblem = nil
    }

    /// Writes `wanted`, then reads it back up to `attempts` times, `pause` apart, until it matches. A Mixer that
    /// stops answering is `unreachable`; one that answers but never matches is `notConfirmed` with what's off.
    private func write(_ wanted: USBReturnRouting, to mixer: any InputSwitchMixer) async -> InputSwitchResult {
        await mixer.setUSBReturns(wanted)
        var off = wanted
        for attempt in 0..<max(attempts, 1) {
            if attempt > 0 || pause > .zero { try? await Task.sleep(for: pause) }
            do throws(InputSwitchProblem) {
                off = wanted.unconfirmed(in: try await mixer.usbReturns())
            } catch {
                return .unreachable(error)
            }
            if off.isEmpty { return .confirmed }
        }
        return .notConfirmed(off)
    }

    /// The same for trims: `trimsNotConfirmed` with the ones that don't read back within 0.01 dB.
    private func write(trims wanted: USBReturnTrims, to mixer: any InputSwitchMixer) async -> InputSwitchResult {
        await mixer.setUSBTrims(wanted)
        var off = wanted
        for attempt in 0..<max(attempts, 1) {
            if attempt > 0 || pause > .zero { try? await Task.sleep(for: pause) }
            do throws(InputSwitchProblem) {
                off = wanted.unconfirmed(in: try await mixer.usbTrims())
            } catch {
                return .unreachable(error)
            }
            if off.isEmpty { return .confirmed }
        }
        return .trimsNotConfirmed(off)
    }
}

extension USBReturnTrims {
    /// The trims of these, as written, that `readBack` doesn't show within 0.01 dB; empty when it shows all of them.
    func unconfirmed(in readBack: USBReturnTrims) -> USBReturnTrims {
        func isOff(_ want: Double, _ got: Double?) -> Bool { got.map { abs($0 - want) > 0.01 } ?? true }
        var off = USBReturnTrims()
        for (channel, db) in channels where isOff(db, readBack.channels[channel]) { off.channels[channel] = db }
        if let aux = auxReturn, isOff(aux, readBack.auxReturn) { off.auxReturn = aux }
        return off
    }
}
