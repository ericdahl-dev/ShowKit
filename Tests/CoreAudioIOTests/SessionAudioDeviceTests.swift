#if os(iOS)
import AudioIO
import AVFAudio
import Testing

@testable import CoreAudioIO

/// The audio session category and options each plan asks iOS for. iOS only: CI runs them on an iOS Simulator.
@Suite("Session audio device: category and options")
struct SessionAudioDeviceTests {
    @Test("A normal Take records only, with no options, exactly as before")
    func recording() {
        #expect(SessionAudioDevice.category(for: .recording) == .record)
        #expect(SessionAudioDevice.options(for: .recording) == [])
    }

    @Test("The monitor experiment plays and records, with Bluetooth for output only")
    func monitorExperiment() {
        #expect(SessionAudioDevice.category(for: .monitorExperiment) == .playAndRecord)
        #expect(SessionAudioDevice.options(for: .monitorExperiment) == [.allowBluetoothA2DP])
    }

    @Test("The shared recording plan mixes with other apps, with no Bluetooth and no speaker (ShowRecorder #1486)")
    func sharedRecording() {
        #expect(SessionAudioDevice.category(for: .sharedRecording) == .playAndRecord)
        #expect(SessionAudioDevice.options(for: .sharedRecording) == [.mixWithOthers])
    }
}
#endif
