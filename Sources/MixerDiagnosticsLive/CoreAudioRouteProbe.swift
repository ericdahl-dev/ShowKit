#if os(macOS)
import CoreAudio
import CoreAudioIO
import Foundation
import MixerDiagnostics
import Synchronization

/// The USB audio route on the Mac (#71), from Core Audio: the interface chosen by UID, or the default input device.
///
/// `route()` asks for the microphone first (`LiveAudioDevices.requireMicrophone`) and throws `microphoneDenied` when the
/// person says no, so a first run doesn't capture silence while macOS is still asking and report no signal.
///
/// A rate trial on the Mac changes the interface's rate for every app on it (Audio MIDI Setup), so trying rates is
/// opt-in: `triesRates` is false unless the person chose "Try each rate". Then `RateProbe` asks for no rate and restores
/// nothing, and notes each rate the interface lists as not tried. When the person opts in, each trial sets the rate
/// through `CoreAudioDevice.settingSampleRate`, and `restore` always sets the original back.
///
/// The device is pinned at the first `route()`, by UID, so a default input that changes partway through a check doesn't
/// move the trials or the restore to another device. Every call reads the device again: a `CoreAudioDevice`'s rate is
/// a snapshot from when it was made.
///
/// `route`, `trial` and `restore` are `@concurrent`: setting a rate waits up to a second for the interface to settle,
/// so they never block the caller's actor.
public final class CoreAudioRouteProbe: AudioRouteProbe {
    public let triesRates: Bool
    private let pinnedUID: Mutex<String?>
    private let requireMicrophone: @Sendable () async throws(RouteProblem) -> Void

    /// - Parameters:
    ///   - deviceUID: the interface to check; nil for the default input device.
    ///   - triesRates: whether the rate check may change the interface's rate. False unless the person opted in.
    public convenience init(deviceUID: String? = nil, triesRates: Bool = false) {
        self.init(deviceUID: deviceUID, triesRates: triesRates) { () async throws(RouteProblem) in
            try await LiveAudioDevices.requireMicrophone()
        }
    }

    /// For tests: `requireMicrophone` stands in for the permission check, so a CI runner never shows a prompt.
    init(deviceUID: String? = nil, triesRates: Bool = false,
         requireMicrophone: @escaping @Sendable () async throws(RouteProblem) -> Void) {
        pinnedUID = Mutex(deviceUID)
        self.triesRates = triesRates
        self.requireMicrophone = requireMicrophone
    }

    @concurrent public func route() async throws(RouteProblem) -> USBAudioFacts? {
        try await requireMicrophone()
        guard let device = device() else { return nil }
        return Self.facts(of: device)
    }

    /// Sets the interface to `sampleRate` and reads back the rate it runs at. Throws `rateRejected` when Core Audio
    /// refuses the rate; an interface that keeps its own rate (an XR18 stays at the rate set on the Mixer) is a trial
    /// at that rate, so the probe notes the rate as not offered. Without `triesRates` it changes nothing and throws
    /// `other`; `RateProbe` never asks then.
    @concurrent public func trial(sampleRate: Double) async throws(RouteProblem) -> RateTrial {
        guard triesRates else { throw .other }
        guard let device = device() else { throw .noRoute }
        do {
            let updated = try CoreAudioDevice.settingSampleRate(Int(sampleRate.rounded()), of: device)
            return RateTrial(requested: sampleRate, actual: updated.sampleRate)
        } catch CoreAudioDevice.SampleRateError.refused {
            throw RouteProblem.rateRejected
        } catch {
            // Taken without an error but not applied: the interface stayed where it was.
            guard let now = self.device() else { throw RouteProblem.routeChanged }
            return RateTrial(requested: sampleRate, actual: now.sampleRate)
        }
    }

    /// Sets the interface back to `sampleRate` when a trial may have moved it. Without `triesRates` nothing was changed,
    /// so nothing is written.
    @concurrent public func restore(sampleRate: Double) async {
        guard triesRates, let device = device(), device.sampleRate != sampleRate else { return }
        _ = try? CoreAudioDevice.settingSampleRate(Int(sampleRate.rounded()), of: device)
    }

    /// The pinned device as it is now, pinning the default input the first time; nil when it's gone or there's none.
    private func device() -> CoreAudioDevice? {
        let devices = CoreAudioDevice.inputDevices()
        return pinnedUID.withLock { uid -> CoreAudioDevice? in
            if let uid { return devices.first { $0.uid == uid } }
            guard let id = CoreAudioDevice.defaultInputDeviceID(), let found = devices.first(where: { $0.id == id }) else { return nil }
            uid = found.uid
            return found
        }
    }

    static func facts(of device: CoreAudioDevice) -> USBAudioFacts {
        let transport = transportType(of: device.id)
        return USBAudioFacts(
            name: device.name, isUSB: transport == kAudioDeviceTransportTypeUSB, portType: transport.map(transportName),
            inputChannels: device.inputChannelCount, outputChannels: device.outputChannelCount, sampleRate: device.sampleRate,
            advertisedRates: USBAudioFacts.advertisedRates(wholeHertz: device.availableSampleRates),
            mixerFamily: MixerFamilyCode(audioInterfaceName: device.name))
    }

    /// The device's transport type (`kAudioDevicePropertyTransportType`): USB, built in, Bluetooth and so on. Read here
    /// rather than through CoreAudioIO, which doesn't expose it.
    static func transportType(of id: AudioDeviceID) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    /// A transport type's name for the report: "USB", "BuiltIn", "Bluetooth", "Virtual", "Aggregate", or its four
    /// characters for any other.
    static func transportName(_ type: UInt32) -> String {
        switch type {
        case kAudioDeviceTransportTypeUSB: "USB"
        case kAudioDeviceTransportTypeBuiltIn: "BuiltIn"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: "Bluetooth"
        case kAudioDeviceTransportTypeVirtual: "Virtual"
        case kAudioDeviceTransportTypeAggregate: "Aggregate"
        default:
            String(decoding: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: type >> $0) }, as: UTF8.self)
                .trimmingCharacters(in: .whitespaces)
        }
    }
}
#endif
