import Testing
@testable import Telemetry

/// take_started's audio_device (#97): a fixed token for the Ready USB audio device, never its name.
@Suite("Audio device telemetry")
struct AudioDeviceTelemetryTests {
    @Test("take_started carries exactly its counts, kinds, family and audio device")
    func takeStartedProperties() {
        let started = TelemetryEvent.takeStarted(channelCount: 18, destinations: .both, mixerFamily: "xAir", audioDevice: .xr18)
        #expect(started.properties == [
            "channel_count": .int(18), "destinations": .string("both"), "mixer_family": .string("xAir"),
            "audio_device": .string("xr18"),
        ])
    }

    @Test("An unknown device is sent as other")
    func other() {
        let started = TelemetryEvent.takeStarted(channelCount: 2, destinations: .device, mixerFamily: nil, audioDevice: .other)
        #expect(started.properties == [
            "channel_count": .int(2), "destinations": .string("device"), "audio_device": .string("other"),
        ])
    }

    @Test("Without an audio device, as an app that hasn't adopted it sends, the property is left out")
    func leftOut() {
        let started = TelemetryEvent.takeStarted(channelCount: 18, destinations: .both, mixerFamily: "xAir")
        #expect(started.properties == [
            "channel_count": .int(18), "destinations": .string("both"), "mixer_family": .string("xAir"),
        ])
        #expect(started == .takeStarted(channelCount: 18, destinations: .both, mixerFamily: "xAir", audioDevice: nil))
    }

    @Test("The tokens are a closed list")
    func closedList() {
        #expect(TelemetryAudioDevice.allCases.map(\.rawValue) == [
            "xr18", "mr18", "x_usb", "x_live", "dn32_usb", "dn32_live", "x32", "m32", "wing", "pioneer_djm", "focusrite",
            "behringer_umc", "audient", "motu", "built_in", "demo", "other",
        ])
    }
}
