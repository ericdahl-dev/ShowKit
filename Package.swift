// swift-tools-version: 6.2
import PackageDescription

// The code ShowRecorder and SoundcheckPlayer share (ShowRecorder #531). Each module is its own library, so an app
// links only what it uses. Moved from ShowRecorder's ShowRecorderKit with its history (#3).
let package = Package(
    name: "ShowKit",
    platforms: [.iOS("26.0"), .macOS("26.0"), .watchOS("26.0")],
    products: [
        .library(name: "AudioIO", targets: ["AudioIO"]),
        .library(name: "CoreAudioIO", targets: ["CoreAudioIO"]),
        .library(name: "BroadcastWave", targets: ["BroadcastWave"]),
        .library(name: "OSC", targets: ["OSC"]),
        .library(name: "MixerLink", targets: ["MixerLink"]),
        .library(name: "AutoGain", targets: ["AutoGain"]),
        .library(name: "Telemetry", targets: ["Telemetry"]),
        .library(name: "Destinations", targets: ["Destinations"]),
        .library(name: "TakeFile", targets: ["TakeFile"]),
        .library(name: "Shows", targets: ["Shows"]),
        .library(name: "Appearance", targets: ["Appearance"]),
        .library(name: "Meters", targets: ["Meters"]),
        .library(name: "MixerDiagnostics", targets: ["MixerDiagnostics"]),
        .library(name: "MixerDiagnosticsLive", targets: ["MixerDiagnosticsLive"]),
    ],
    targets: [
        // The audio I/O boundary and a fake device. No platform audio frameworks.
        .target(name: "AudioIO"),
        // Core Audio devices on macOS. Empty on other platforms.
        .target(name: "CoreAudioIO", dependencies: ["AudioIO"]),
        // Broadcast WAV Stem files.
        .target(name: "BroadcastWave"),
        // Open Sound Control messages and bundles. Pure encoding, no networking.
        .target(name: "OSC"),
        // The Mixer Link: mixer drivers (X Air, X32, WING) over UDP.
        .target(name: "MixerLink", dependencies: ["OSC", "AutoGain", "Telemetry"]),
        // Auto-gain: the closed-loop rule that steps a channel's preamp to a target Average level. Pure logic.
        .target(name: "AutoGain"),
        // Crash reports and usage: the sharing switch, the install ID and the fixed list of events, handed to sinks.
        // No SDKs here; each app adds its own sinks. Never called from the real-time audio path.
        .target(name: "Telemetry"),
        // Where Takes are written: the Drive folder chosen by the operator, and the Device.
        .target(name: "Destinations"),
        // A Take's Take.json: what was recorded, its Markers, Gaps, Dropouts and Repairs.
        .target(name: "TakeFile", dependencies: ["Destinations"]),
        // Reading Shows and Takes from their folders on the Device or the Drive, and opening a Take to play it back.
        .target(name: "Shows", dependencies: ["Destinations", "TakeFile", "BroadcastWave"]),
        // How the apps look: System, Dark and Sunlight, their wording and stored choice, and the colors of each, with the SwiftUI pieces that apply them.
        .target(name: "Appearance"),
        // The level meters: each channel's peak and VU reading, the lane layout, and the meter grid view (SwiftUI).
        .target(name: "Meters", dependencies: ["Appearance", "MixerLink"]),
        // Mixer Check's diagnostics (#71): every check's logic, its results and in-memory fakes. Pure, so it builds and
        // tests on Linux; the Apple adapters come in their own module.
        .target(name: "MixerDiagnostics", dependencies: ["AudioIO"]),
        // Mixer Check's Apple adapters (#71): the live device facts, the audio route probes and the audio devices on iOS
        // and the Mac. Every file is behind an OS or framework check, so on Linux this builds empty.
        .target(name: "MixerDiagnosticsLive", dependencies: ["MixerDiagnostics", "AudioIO", "CoreAudioIO", "MixerLink"]),
        .testTarget(name: "AudioIOTests", dependencies: ["AudioIO"]),
        .testTarget(name: "BroadcastWaveTests", dependencies: ["BroadcastWave"]),
        .testTarget(name: "OSCTests", dependencies: ["OSC"]),
        // Scenes/ holds the simulator's scene files, read by path (#filePath), so they aren't bundled resources.
        .testTarget(name: "MixerLinkTests", dependencies: ["MixerLink", "OSC", "AutoGain", "Telemetry", "AudioIO"], exclude: ["Scenes"]),
        .testTarget(name: "AutoGainTests", dependencies: ["AutoGain"]),
        .testTarget(name: "TelemetryTests", dependencies: ["Telemetry"]),
        .testTarget(name: "DestinationsTests", dependencies: ["Destinations"]),
        .testTarget(name: "ShowsTests", dependencies: ["Shows", "TakeFile", "BroadcastWave", "Destinations"]),
        .testTarget(name: "AppearanceTests", dependencies: ["Appearance"]),
        .testTarget(name: "MetersTests", dependencies: ["Meters"]),
        // OSC only to check that redacted OSC bytes still decode.
        .testTarget(name: "MixerDiagnosticsTests", dependencies: ["MixerDiagnostics", "AudioIO", "OSC"]),
        // iOS only (SessionAudioDevice): on macOS and Linux it builds empty.
        .testTarget(name: "CoreAudioIOTests", dependencies: ["CoreAudioIO", "AudioIO"]),
        // macOS only: on Linux it builds empty.
        .testTarget(name: "MixerDiagnosticsLiveTests", dependencies: ["MixerDiagnosticsLive", "MixerDiagnostics", "CoreAudioIO", "MixerLink"]),
    ]
)
