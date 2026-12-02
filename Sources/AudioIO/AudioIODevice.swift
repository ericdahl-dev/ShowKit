/// One block of input audio, delivered on the real-time audio thread.
///
/// Samples are planar 32-bit float: `channels[c][f]` is frame `f` of USB Channel `c`.
/// The pointers are only valid for the duration of the callback.
public struct AudioBlock {
    public let channels: UnsafePointer<UnsafePointer<Float>>
    public let channelCount: Int
    public let frameCount: Int
    public let hostTime: UInt64

    public init(channels: UnsafePointer<UnsafePointer<Float>>, channelCount: Int, frameCount: Int, hostTime: UInt64) {
        self.channels = channels
        self.channelCount = channelCount
        self.frameCount = frameCount
        self.hostTime = hostTime
    }
}

/// Called on the real-time audio thread for every input block.
///
/// Implementations must not allocate, lock, log, or touch the file system, UI or network (ADR 0002).
public typealias AudioInputHandler = @Sendable (AudioBlock) -> Void

/// The audio I/O boundary: a full-duplex device on one clock.
///
/// Input is used here. Output is `AudioOutputDevice` (#531, SoundcheckPlayer), which an interface adopts too when it
/// plays back; `outputChannelCount` says how many it has either way.
public protocol AudioIODevice: AnyObject, Sendable {
    var name: String { get }
    var inputChannelCount: Int { get }
    var outputChannelCount: Int { get }
    var sampleRate: Double { get }

    /// Starts the device. `input` is called on the real-time thread until `stop()` returns.
    func start(input: @escaping AudioInputHandler) throws
    func stop()
}

/// One block of output audio to fill, on the real-time audio thread (#531, SoundcheckPlayer).
///
/// Samples are planar 32-bit float: `channels[c][f]` is frame `f` of output channel `c` (USB return `c + 1` on a Mixer).
/// The buffers arrive zeroed, so a channel left alone plays silence. The pointers are only valid during the callback.
public struct AudioOutputBlock {
    public let channels: UnsafePointer<UnsafeMutablePointer<Float>>
    public let channelCount: Int
    public let frameCount: Int
    public let hostTime: UInt64

    public init(channels: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frameCount: Int, hostTime: UInt64) {
        self.channels = channels
        self.channelCount = channelCount
        self.frameCount = frameCount
        self.hostTime = hostTime
    }
}

/// Called on the real-time audio thread to fill every output block.
///
/// Implementations must not allocate, lock, log, or touch the file system, UI or network (ADR 0002). Build the closure
/// outside any @MainActor code: one made there is main-actor isolated, and Swift 6 traps when the audio thread calls it
/// (found by the XR18 spike, SoundcheckPlayer #13).
public typealias AudioOutputHandler = @Sendable (AudioOutputBlock) -> Void

/// The output side of the audio I/O boundary (#531): an interface that plays, one channel per output in order.
///
/// A device built on the platform's audio engine takes the hardware's own channel layout: on iOS a layout made up as
/// "discrete" lost the XR18's outputs 1-2 (SoundcheckPlayer #13).
public protocol AudioOutputDevice: AnyObject, Sendable {
    var name: String { get }
    var outputChannelCount: Int { get }
    var sampleRate: Double { get }

    /// Starts output. `output` is called on the real-time thread until `stopOutput()` returns.
    func start(output: @escaping AudioOutputHandler) throws
    func stopOutput()
}
