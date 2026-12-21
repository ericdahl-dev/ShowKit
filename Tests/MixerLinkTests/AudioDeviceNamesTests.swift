import AudioIO
import MixerLink
import Telemetry
import Testing

/// The Ready USB audio device's token for take_started (#97), from its name. The whole name must have a known shape;
/// anything else, a device renamed with a person's name included, is other, so nothing the operator typed is sent.
@Suite("Audio device names")
struct AudioDeviceNamesTests {
    @Test("Each known name is its token",
          arguments: [
              ("X18/XR18", TelemetryAudioDevice.xr18), ("XR18", .xr18), ("X18", .xr18), ("x18/xr18", .xr18),
              ("X18/XR18 #2", .xr18), ("MR18", .mr18),
              ("X-USB", .xUSB), ("X-LIVE", .xLive), ("DN32-USB", .dn32USB), ("DN32-LIVE", .dn32Live), ("X32", .x32), ("M32", .m32),
              ("WING", .wing),
              ("DJM-900NXS2", .pioneerDJM), ("DJM-A9", .pioneerDJM), ("DJM-V10", .pioneerDJM), ("Pioneer DJM-750MK2", .pioneerDJM),
              ("Scarlett 2i2 USB", .focusrite), ("Scarlett 18i20 USB", .focusrite), ("Scarlett 4i4 4th Gen", .focusrite),
              ("Scarlett Solo USB", .focusrite), ("Focusrite Scarlett 2i2", .focusrite), ("Clarett+ 8Pre", .focusrite),
              ("UMC1820", .behringerUMC), ("UMC404HD 192k", .behringerUMC), ("Behringer UMC202HD", .behringerUMC),
              ("Audient EVO4", .audient), ("EVO8", .audient), ("Audient iD14", .audient),
              ("MOTU M2", .motu), ("MOTU M4", .motu),
              ("iPhone Microphone", .builtIn), ("iPad Microphone", .builtIn), ("MacBook Pro Microphone", .builtIn),
              ("MacBook Air Microphone", .builtIn), ("Built-in Microphone", .builtIn), ("iMac Microphone", .builtIn),
              ("Demo signal (18 channels)", .demo), ("Demo signal (32 channels)", .demo),
          ])
    func known(name: String, token: TelemetryAudioDevice) {
        #expect(TelemetryAudioDevice(audioInterfaceName: name) == token)
    }

    @Test("Every name MixerFamily reads as a Mixer has a token of its own",
          arguments: ["X18/XR18", "XR18", "MR18", "X18", "X-USB", "X-LIVE", "DN32-USB", "DN32-LIVE", "X32", "M32", "WING"])
    func mixerFamilyNames(name: String) {
        #expect(TelemetryAudioDevice(audioInterfaceName: name) != .other)
    }

    @Test("A name not on the list is other",
          arguments: ["Studio Display Microphone", "AirPods Pro", "Zoom H6", "USB Audio Device", "Aggregate Device",
                      "Multi-Output Device", "BlackHole 2ch", "", " ", "-", "M2", "DJM", "Scarlett", "UMC", "Demo signal",
                      "Demo signal (lots of channels)"])
    func unlisted(name: String) {
        #expect(TelemetryAudioDevice(audioInterfaceName: name) == .other)
    }

    @Test("A device renamed with a person's name is other, even around a known name",
          arguments: ["Eric's XR18", "Eric's X18/XR18", "XR18 Eric", "Eric's iPhone Microphone", "Eric's Scarlett 2i2 USB",
                      "Scarlett 2i2 Eric", "Main Room DJM-900NXS2", "DJM-900NXS2 Eric", "Eric X-USB", "Eric Dahl's MacBook Pro Microphone",
                      "WING Eric", "Pioneer Eric DJM-A9", "Demo signal (18 channels) Eric", "XR18 #Eric"])
    func renamed(name: String) {
        #expect(TelemetryAudioDevice(audioInterfaceName: name) == .other)
    }

    @Test("A name that only looks like a known one, in other scripts or with hidden characters, is other",
          arguments: ["ＸＲ18", "XR１８", "XR18\u{200B}", "\u{202E}XR18", "Х32", "DJM-９00", "Scarlett 2i2 USB\u{301}", "XR18\u{0}Eric"])
    func unicode(name: String) {
        #expect(TelemetryAudioDevice(audioInterfaceName: name) == .other)
    }

    @Test("A long name is other")
    func long() {
        #expect(TelemetryAudioDevice(audioInterfaceName: String(repeating: "XR18", count: 1000)) == .other)
        #expect(TelemetryAudioDevice(audioInterfaceName: "DJM-" + String(repeating: "9", count: 100)) == .other)
    }

    @Test("A Ready device's token is the same at every sample rate", arguments: [44_100.0, 48_000.0, 88_200.0, 96_000.0])
    func everySampleRate(sampleRate: Double) {
        let devices = [
            (FakeAudioDevice(name: "X18/XR18", inputChannelCount: 18, sampleRate: sampleRate), TelemetryAudioDevice.xr18),
            (FakeAudioDevice(name: "X-USB", inputChannelCount: 32, sampleRate: sampleRate), .xUSB),
            (FakeAudioDevice(name: "Scarlett 18i20 USB", inputChannelCount: 18, sampleRate: sampleRate), .focusrite),
            (FakeAudioDevice(name: "Eric's XR18", inputChannelCount: 18, sampleRate: sampleRate), .other),
        ]
        for (device, token) in devices {
            #expect(device.sampleRate == sampleRate)
            #expect(TelemetryAudioDevice(audioInterfaceName: device.name) == token)
        }
    }
}
