#if os(macOS)
import CoreAudioIO
import Foundation
import MixerDiagnostics
import Testing

@testable import MixerDiagnosticsLive

/// Smoke tests of the Core Audio USB describer (#71) on the Mac. A CI runner is a virtual Mac, usually with no audio
/// interface, so these check that it describes some device or none without crashing, that every number it gives is
/// well formed, and that the device's UID never reaches the report. Only a real Mixer checks the contents.
@Suite("Mixer diagnostics: the Core Audio USB describer")
struct CoreAudioDescriberTests {
    @Test("Describing the default input returns a description or nil, and never crashes")
    func defaultInput() async throws {
        guard let description = await CoreAudioDescriber().describe() else { return }
        try Self.checkWellFormed(description)
    }

    @Test("Every input device on this Mac is described with well-formed values, and without its UID")
    func everyInput() async throws {
        for device in CoreAudioDevice.inputDevices() {
            let described = await CoreAudioDescriber(deviceUID: device.uid).describe()
            let description = try #require(described, "\(device.name)")
            #expect(description.name == device.name)
            try Self.checkWellFormed(description)
            let json = String(decoding: try JSONEncoder().encode(description), as: UTF8.self)
            if !device.uid.isEmpty {
                #expect(!json.contains(device.uid), "the device UID must never be recorded")
            }
        }
    }

    @Test("A device that isn't there is described as nil")
    func missingDevice() async {
        let described = await CoreAudioDescriber(deviceUID: "no-such-device-\(UUID().uuidString)").describe()
        #expect(described == nil)
    }

    static func checkWellFormed(_ description: USBDescription) throws {
        #expect(!description.name.isEmpty)
        #expect(description.nominalRate.isFinite && description.nominalRate >= 0)
        for range in description.availableRateRanges ?? [] {
            #expect(range.isWellFormed, "\(range)")
        }
        if let range = description.bufferFrameRange { #expect(range.isWellFormed, "\(range)") }
        if let seconds = description.ioBufferSeconds { #expect(seconds.isFinite && seconds >= 0) }
        for side in [description.input, description.output].compactMap({ $0 }) {
            #expect(side.channelCount >= 0)
            #expect(side.channels.count == side.channelCount)
            #expect(side.channels.map(\.number) == Array(stride(from: 1, through: side.channelCount, by: 1)))
            #expect(side.channels.allSatisfy { $0.name != "" })
            for stream in side.streams ?? [] {
                for format in [stream.physicalFormat].compactMap({ $0 }) + (stream.availableFormats ?? []) {
                    #expect(format.sampleRate.map { $0.isFinite } ?? true)
                    #expect(format.sampleRateRange.map(\.isWellFormed) ?? true)
                    #expect(format.formatID.utf8.count == 4 || format.formatID.hasPrefix("0x"))
                }
            }
        }
        if let clock = description.clock {
            #expect(!(clock.sources ?? []).isEmpty)
        }
        // Encodes without throwing: every number is finite.
        _ = try JSONEncoder().encode(description)
    }
}
#endif
