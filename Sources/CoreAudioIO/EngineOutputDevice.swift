#if os(iOS) || os(macOS)
import AudioIO
import AVFAudio
#if os(macOS)
import CoreAudio
#endif

/// Output to the current audio interface through `AVAudioEngine` (ShowKit#4, SoundcheckPlayer #531): every output
/// channel, in order, filled by an `AudioOutputHandler` on the real-time thread.
///
/// On iOS it plays to the session's current route, so the caller sets a category that plays (`.playback` or
/// `.playAndRecord`) and activates the session first; this never touches the session. On the Mac it plays to the
/// default output device, or to `deviceID`.
///
/// Two lessons from the XR18 test (SoundcheckPlayer #13) are built in: the source format uses the hardware's own channel
/// layout (a made-up "discrete" one lost the XR18's outputs 1-2 on iOS), and the render closure is made in a
/// nonisolated static function (one made in @MainActor code traps on the audio thread). Nothing on the audio thread
/// allocates: the table of channel pointers is allocated once, here.
public final class EngineOutputDevice: AudioOutputDevice, @unchecked Sendable {
    public enum Failure: Error, Equatable {
        /// The output hardware reports no channels or no sample rate.
        case noOutput
    }

    public let name: String
    public let outputChannelCount: Int
    public let sampleRate: Double

    private let engine: AVAudioEngine
    private let format: AVAudioFormat
    private let pointers: UnsafeMutablePointer<UnsafeMutablePointer<Float>>
    /// What `pointers` holds until the first render fills it.
    private let placeholder: UnsafeMutablePointer<Float>
    private var source: AVAudioSourceNode?

    #if os(macOS)
    /// The interface to play to, or nil for the default output device.
    public init(name: String, deviceID: AudioDeviceID? = nil) throws {
        let engine = AVAudioEngine()
        if let deviceID { try engine.outputNode.auAudioUnit.setDeviceID(deviceID) }
        let hardware = try Self.hardwareFormat(of: engine)
        self.engine = engine
        format = hardware.format
        outputChannelCount = hardware.channels
        sampleRate = hardware.sampleRate
        self.name = name
        placeholder = UnsafeMutablePointer<Float>.allocate(capacity: 1)
        pointers = Self.pointerTable(hardware.channels, placeholder: placeholder)
    }
    #else
    public init(name: String) throws {
        let engine = AVAudioEngine()
        let hardware = try Self.hardwareFormat(of: engine)
        self.engine = engine
        format = hardware.format
        outputChannelCount = hardware.channels
        sampleRate = hardware.sampleRate
        self.name = name
        placeholder = UnsafeMutablePointer<Float>.allocate(capacity: 1)
        pointers = Self.pointerTable(hardware.channels, placeholder: placeholder)
    }
    #endif

    deinit {
        stopOutput()
        pointers.deallocate()
        placeholder.deallocate()
    }

    public func start(output: @escaping AudioOutputHandler) throws {
        stopOutput()
        let node = Self.makeSource(format: format, pointers: pointers, channelCount: outputChannelCount, output: output)
        engine.attach(node)
        engine.connect(node, to: engine.outputNode, format: format)
        source = node
        do {
            try engine.start()
        } catch {
            stopOutput()
            throw error
        }
    }

    public func stopOutput() {
        engine.stop()
        if let source { engine.detach(source) }
        source = nil
    }

    // MARK: - Setup

    /// The output's own format: its channel layout when it gives one (the XR18 gives "use channel descriptions", tag 0),
    /// else one discrete channel per output.
    private static func hardwareFormat(of engine: AVAudioEngine) throws -> (format: AVAudioFormat, channels: Int, sampleRate: Double) {
        let hardware = engine.outputNode.outputFormat(forBus: 0)
        guard hardware.channelCount > 0, hardware.sampleRate > 0,
              let layout = hardware.channelLayout
                ?? AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | hardware.channelCount) else {
            throw Failure.noOutput
        }
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: hardware.sampleRate, interleaved: false,
                                   channelLayout: layout)
        return (format, Int(hardware.channelCount), hardware.sampleRate)
    }

    /// The channel pointer table, holding `placeholder` until the first render sets each entry.
    private static func pointerTable(_ count: Int, placeholder: UnsafeMutablePointer<Float>) -> UnsafeMutablePointer<UnsafeMutablePointer<Float>> {
        let table = UnsafeMutablePointer<UnsafeMutablePointer<Float>>.allocate(capacity: max(count, 1))
        table.initialize(repeating: placeholder, count: max(count, 1))
        return table
    }

    /// A static function of a class with no actor isolation, so the render closure carries none for Swift 6 to check on
    /// the audio thread. Never move this into @MainActor code.
    private static func makeSource(
        format: AVAudioFormat, pointers: UnsafeMutablePointer<UnsafeMutablePointer<Float>>, channelCount: Int,
        output: @escaping AudioOutputHandler
    ) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, timestamp, frameCount, audioBufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
            let frames = Int(frameCount)
            var filled = 0
            for index in 0..<min(buffers.count, channelCount) {
                guard let data = buffers[index].mData?.assumingMemoryBound(to: Float.self) else { break }
                data.update(repeating: 0, count: frames)
                pointers[index] = data
                filled += 1
            }
            output(AudioOutputBlock(channels: UnsafePointer(pointers), channelCount: filled, frameCount: frames,
                                    hostTime: timestamp.pointee.mHostTime))
            return noErr
        }
    }
}
#endif
