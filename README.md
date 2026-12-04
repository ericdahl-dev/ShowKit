# ShowKit

The Swift package shared by ShowRecorder and SoundcheckPlayer: reading Shows and Takes, Broadcast WAV Stems, USB audio (AudioIO, CoreAudioIO), OSC and the Mixer Link, the Drive, and the level meters.

Moved here from ShowRecorder's `Packages/ShowRecorderKit` with its git history (#3, from ShowRecorder main at 6b143ab). Each module is its own library product, and each app depends on an exact ShowKit version.

| Module | What |
|---|---|
| AudioIO, CoreAudioIO | The audio I/O boundary (and a fake device for tests); Core Audio devices on macOS |
| BroadcastWave | Broadcast WAV Stem files |
| OSC, MixerLink, AutoGain | Open Sound Control, the Mixer Link drivers (X Air, X32, WING), switching a Mixer's inputs to USB and back (`InputSwitch`), auto-gain |
| Telemetry | Crash reports and usage events, with no SDKs (each app adds its own sinks) |
| Destinations, TakeFile, Shows | The Device and Drive, `Take.json`, and reading Shows and Takes (including opening one to play back, and where its Marker jumps and skips land) |
| Appearance | System, Dark and Sunlight: their names and footnotes, the stored choice, the colors of each, and the SwiftUI pieces that apply them |
| Meters | Level meters: each channel's peak and VU reading, the lane layout, and the meter grid view (SwiftUI) |

Run the tests on a Mac with `swift test`. CI runs them in Debug and Release on every pull request.

**Releasing:** tag a semantic version (`0.1.0`, …) on `main` once CI is green, then bump the exact version in each app that wants the change. A ShowRecorder release branch cut before an app moved to ShowKit keeps its own copy; port a fix to it by hand.
