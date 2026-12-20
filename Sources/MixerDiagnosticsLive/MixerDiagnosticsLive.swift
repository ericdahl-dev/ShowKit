// Mixer Check's Apple adapters (#71): the live versions of the seams in MixerDiagnostics. `LiveDeviceFacts` reads the
// device's model and OS, `SessionRouteProbe` (iOS) and `CoreAudioRouteProbe` (macOS) read and try the USB audio route,
// `SessionDescriber` (iOS) and `CoreAudioDescriber` (macOS) describe the USB interface in full for the report, and
// `LiveAudioDevices` makes the input and output devices the capture and the tone sweep run on.
//
// Every file is behind `#if os(iOS)`, `os(macOS)`, `canImport(Darwin)` or `canImport(Network)`, so on Linux the module
// builds empty. They are compiled and smoke-tested on macOS CI; the iOS ones are only compiled, by CI's iOS build step;
// and only a real device with a Mixer plugged in checks any of them for real.
