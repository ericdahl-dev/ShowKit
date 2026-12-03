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
/// launch, even after a crash. It is cleared only when the Mixer reads back as it was, or when the operator says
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
    private let mixer: (String) -> any InputSwitchMixer

    /// `mixer` makes the adapter for the Mixer at an address, once for each plan, switch or Restore. A write is read
    /// back up to `attempts` times, `pause` apart, until it matches.
    public init(host: String?, store: any InputSwitchStore, attempts: Int = 3, pause: Duration = .milliseconds(150),
                mixer: @escaping (String) -> any InputSwitchMixer) {
        self.host = host
        self.store = store
        self.attempts = attempts
        self.pause = pause
        self.mixer = mixer
        pending = store.load().flatMap(InputSwitchRecord.init(stored:))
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
        let merged: InputSwitchRecord
        switch record.merged(into: pending) {
        case .success(let record): merged = record
        case .failure(.otherMixerPending(let other)): return .otherMixerPending(other)
        case .failure(.restoreFirst): return .restoreFirst
        }
        store.save(merged.stored())
        pending = merged
        restoreProblem = nil
        let mixer = mixer(record.host)
        var result = InputSwitchResult.confirmed
        if !record.change.isEmpty { result = await write(record.change, to: mixer) }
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

    // Stubs so the tests build and fail on what they check.
    public func capabilities() async -> Result<InputSwitchCapabilities, InputSwitchProblem>? { nil }
    public func setSources(_ wanted: USBReturnRouting) async -> InputSwitchResult? { nil }
    public func setAllSources(onUSB: Bool) async -> InputSwitchResult? { nil }
    public func setAllUSBTrimsToZero() async -> InputSwitchResult? { nil }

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
