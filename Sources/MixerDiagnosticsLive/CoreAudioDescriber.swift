#if os(macOS)
import CoreAudio
import CoreAudioIO
import Foundation
import MixerDiagnostics

/// The USB description on the Mac (#71), from Core Audio: the interface chosen by UID, or the default input device.
///
/// It reads the device's name, maker, model UID and transport; its rates as Core Audio's ranges; its buffer and buffer
/// range; for each direction the channel counts, each channel's name, the latency and safety offset, each stream's
/// physical and available formats and latency, and the data sources; and the clock, when the device has a clock
/// selector. It never reads `kAudioDevicePropertyDeviceUID` into the description, which can carry a serial number or
/// where the device is plugged in: the UID only picks the device. It changes nothing, and asks for no permission.
///
/// `describe()` is `@concurrent`: Core Audio's property calls can block, so they never run on the caller's actor.
public struct CoreAudioDescriber: USBDescriber {
    /// The device to describe; nil for the default input device.
    public let deviceUID: String?

    public init(deviceUID: String? = nil) {
        self.deviceUID = deviceUID
    }

    @concurrent public func describe() async -> USBDescription? {
        let devices = CoreAudioDevice.inputDevices()
        let device: CoreAudioDevice?
        if let deviceUID {
            device = devices.first { $0.uid == deviceUID }
        } else {
            device = CoreAudioDevice.defaultInputDeviceID().flatMap { id in devices.first { $0.id == id } }
        }
        guard let device else { return nil }
        return Self.description(of: device.id, name: device.name)
    }

    static func description(of id: AudioObjectID, name: String) -> USBDescription {
        let rate = scalar(Float64(0), kAudioDevicePropertyNominalSampleRate, of: id) ?? 0
        let bufferFrames = scalar(UInt32(0), kAudioDevicePropertyBufferFrameSize, of: id).map(Int.init)
        let ranges = array(AudioValueRange(), kAudioDevicePropertyAvailableNominalSampleRates, of: id)?
            .compactMap { RateRange.finite(minimum: $0.mMinimum, maximum: $0.mMaximum) }
        let bufferRange = scalar(AudioValueRange(), kAudioDevicePropertyBufferFrameSizeRange, of: id)
            .flatMap { RateRange.finite(minimum: $0.mMinimum, maximum: $0.mMaximum) }
        return USBDescription(
            name: string(kAudioObjectPropertyName, of: id) ?? name,
            manufacturer: string(kAudioObjectPropertyManufacturer, of: id),
            modelUID: string(kAudioDevicePropertyModelUID, of: id),
            transport: CoreAudioRouteProbe.transportType(of: id).map(CoreAudioRouteProbe.transportName),
            nominalRate: rate.isFinite ? rate : 0,
            availableRateRanges: ranges,
            ioBufferSeconds: bufferFrames.flatMap { rate > 0 && rate.isFinite ? Double($0) / rate : nil },
            bufferFrames: bufferFrames,
            bufferFrameRange: bufferRange,
            clock: clock(of: id),
            input: side(of: id, scope: kAudioObjectPropertyScopeInput),
            output: side(of: id, scope: kAudioObjectPropertyScopeOutput))
    }

    /// One direction; nil when the device has no channels that way.
    static func side(of id: AudioObjectID, scope: AudioObjectPropertyScope) -> USBSide? {
        let count = channelCount(of: id, scope: scope)
        guard count > 0 else { return nil }
        let channels = (1...count).map { channel in
            ChannelFacts(number: channel, name: string(kAudioObjectPropertyElementName, scope: scope, element: UInt32(channel), of: id))
        }
        let streams = array(AudioStreamID(0), kAudioDevicePropertyStreams, scope: scope, of: id)?.map(stream)
        let sourceIDs = array(UInt32(0), kAudioDevicePropertyDataSources, scope: scope, of: id)
        let sourceNames = sourceIDs?.compactMap { translatedName(kAudioDevicePropertyDataSourceNameForIDCFString, scope: scope, of: id, for: $0) }
        let selected = scalar(UInt32(0), kAudioDevicePropertyDataSource, scope: scope, of: id)
            .flatMap { translatedName(kAudioDevicePropertyDataSourceNameForIDCFString, scope: scope, of: id, for: $0) }
        return USBSide(
            channelCount: count,
            latencyFrames: scalar(UInt32(0), kAudioDevicePropertyLatency, scope: scope, of: id).map(Int.init),
            safetyOffsetFrames: scalar(UInt32(0), kAudioDevicePropertySafetyOffset, scope: scope, of: id).map(Int.init),
            streams: streams,
            channels: channels,
            dataSources: sourceNames.flatMap { $0.isEmpty ? nil : $0 },
            selectedDataSource: selected)
    }

    /// A stream's physical format, the formats it offers, and its latency.
    static func stream(_ id: AudioStreamID) -> StreamFacts {
        let physical = scalar(AudioStreamBasicDescription(), kAudioStreamPropertyPhysicalFormat, of: id).map { format(of: $0) }
        let available = array(AudioStreamRangedDescription(), kAudioStreamPropertyAvailablePhysicalFormats, of: id)?.map { ranged in
            format(of: ranged.mFormat, range: RateRange.finite(minimum: ranged.mSampleRateRange.mMinimum,
                                                               maximum: ranged.mSampleRateRange.mMaximum))
        }
        return StreamFacts(physicalFormat: physical, availableFormats: available,
                           latencyFrames: scalar(UInt32(0), kAudioStreamPropertyLatency, of: id).map(Int.init))
    }

    static func format(of description: AudioStreamBasicDescription, range: RateRange? = nil) -> StreamFormat {
        StreamFormat(sampleRate: description.mSampleRate.isFinite ? description.mSampleRate : nil, sampleRateRange: range,
                     bitsPerChannel: Int(description.mBitsPerChannel), formatID: StreamFormat.fourCharacterCode(description.mFormatID),
                     channelsPerFrame: Int(description.mChannelsPerFrame))
    }

    /// The clock; nil when the device has no clock selector (no clock sources).
    static func clock(of id: AudioObjectID) -> ClockFacts? {
        guard let sources = array(UInt32(0), kAudioDevicePropertyClockSources, of: id), !sources.isEmpty else { return nil }
        return ClockFacts(
            domain: scalar(UInt32(0), kAudioDevicePropertyClockDomain, of: id).map(Int.init),
            source: scalar(UInt32(0), kAudioDevicePropertyClockSource, of: id).map(Int.init),
            sources: sources.map { source in
                ClockSourceFacts(id: Int(source), name: translatedName(kAudioDevicePropertyClockSourceNameForIDCFString, of: id, for: source))
            })
    }

    // MARK: Core Audio properties

    static func address(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope,
                        element: AudioObjectPropertyElement) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    /// One fixed-size value; nil when the object doesn't have the property or reading it fails.
    static func scalar<Value>(_ initial: Value, _ selector: AudioObjectPropertySelector,
                              scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                              element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain, of id: AudioObjectID) -> Value? {
        var property = address(selector, scope: scope, element: element)
        guard AudioObjectHasProperty(id, &property) else { return nil }
        var value = initial
        var size = UInt32(MemoryLayout<Value>.size)
        guard AudioObjectGetPropertyData(id, &property, 0, nil, &size, &value) == noErr, size == UInt32(MemoryLayout<Value>.size) else {
            return nil
        }
        return value
    }

    /// A list of fixed-size values; nil when the object doesn't have the property or reading it fails.
    static func array<Value>(_ initial: Value, _ selector: AudioObjectPropertySelector,
                             scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                             element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain, of id: AudioObjectID) -> [Value]? {
        var property = address(selector, scope: scope, element: element)
        guard AudioObjectHasProperty(id, &property) else { return nil }
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &property, 0, nil, &size) == noErr else { return nil }
        let stride = MemoryLayout<Value>.stride
        let count = Int(size) / stride
        guard count > 0 else { return [] }
        var values = [Value](repeating: initial, count: count)
        // Asks for whole values only, so Core Audio never writes past the array.
        size = UInt32(count * stride)
        guard AudioObjectGetPropertyData(id, &property, 0, nil, &size, &values) == noErr else { return nil }
        return Array(values.prefix(Int(size) / stride))
    }

    /// A CFString property; nil when missing, failed or empty.
    static func string(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                       element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain, of id: AudioObjectID) -> String? {
        var property = address(selector, scope: scope, element: element)
        guard AudioObjectHasProperty(id, &property) else { return nil }
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &property, 0, nil, &size, &value) == noErr, let value else { return nil }
        let text = value.takeRetainedValue() as String
        return text.isEmpty ? nil : text
    }

    /// The name Core Audio gives an ID (a clock or data source), through an `AudioValueTranslation`; nil when missing,
    /// failed or empty.
    static func translatedName(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                               of id: AudioObjectID, for value: UInt32) -> String? {
        var property = address(selector, scope: scope, element: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(id, &property) else { return nil }
        var input = value
        var output: Unmanaged<CFString>?
        let status = withUnsafeMutablePointer(to: &input) { inputPointer in
            withUnsafeMutablePointer(to: &output) { outputPointer in
                var translation = AudioValueTranslation(
                    mInputData: UnsafeMutableRawPointer(inputPointer), mInputDataSize: UInt32(MemoryLayout<UInt32>.size),
                    mOutputData: UnsafeMutableRawPointer(outputPointer), mOutputDataSize: UInt32(MemoryLayout<Unmanaged<CFString>?>.size))
                var size = UInt32(MemoryLayout<AudioValueTranslation>.size)
                return AudioObjectGetPropertyData(id, &property, 0, nil, &size, &translation)
            }
        }
        guard status == noErr, let output else { return nil }
        let text = output.takeRetainedValue() as String
        return text.isEmpty ? nil : text
    }

    /// The channels in one direction, from the stream configuration's buffers.
    static func channelCount(of id: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
        var property = address(kAudioDevicePropertyStreamConfiguration, scope: scope, element: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &property, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &property, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}
#endif
