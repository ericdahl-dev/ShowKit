/// Feeds the headphone monitor (#233) from an input device: every block goes to the recorder's handler first, as it
/// came, then the block's first channel is copied into the monitor's ring. The copy never waits: a full ring drops it.
public final class MonitorTap: AudioIODevice {
    private let device: any AudioIODevice
    public let ring: MonitorRing

    public init(_ device: any AudioIODevice, ring: MonitorRing) {
        self.device = device
        self.ring = ring
    }

    public var name: String { device.name }
    public var inputChannelCount: Int { device.inputChannelCount }
    public var outputChannelCount: Int { device.outputChannelCount }
    public var sampleRate: Double { device.sampleRate }

    public func start(input: @escaping AudioInputHandler) throws {
        let ring = ring
        try device.start { block in
            input(block)
            if block.channelCount > 0 { ring.write(block.channels[0], count: block.frameCount) }
        }
    }

    public func stop() { device.stop() }
}

/// How the audio session is set up for a recording: record only (every normal Take), record while other apps keep
/// playing (`sharedRecording`, ShowRecorder #1486), or record and play to headphones for the monitor experiment (#233). Bluetooth may carry the output, never the input: a headset's mic must
/// not take over from the input being recorded.
public struct AudioSessionPlan: Equatable, Sendable {
    public var playsOutput: Bool
    /// Bluetooth headphones for output only (A2DP).
    public var allowsBluetoothOutput: Bool
    /// A Bluetooth headset as input too (HFP). Never, in any plan.
    public var allowsBluetoothInput: Bool
    /// Play through the phone's speaker when nothing is plugged in.
    public var defaultToSpeaker: Bool
    /// Ask iOS for the chosen input. Not for the monitor experiment: on an iPhone, asking for the built-in mic while
    /// playing too takes the whole built-in route, so the output stays on the receiver instead of the headphones
    /// (#233, first device run). With no Bluetooth input allowed, the built-in mic is the input anyway.
    public var pinsPreferredInput: Bool
    /// Let other apps keep playing while this one records (for example a backing-track player on the same USB route),
    /// rather than silencing or interrupting them.
    public var mixesWithOthers: Bool

    public init(
        playsOutput: Bool, allowsBluetoothOutput: Bool, allowsBluetoothInput: Bool, defaultToSpeaker: Bool,
        pinsPreferredInput: Bool, mixesWithOthers: Bool = false
    ) {
        self.playsOutput = playsOutput
        self.allowsBluetoothOutput = allowsBluetoothOutput
        self.allowsBluetoothInput = allowsBluetoothInput
        self.defaultToSpeaker = defaultToSpeaker
        self.pinsPreferredInput = pinsPreferredInput
        self.mixesWithOthers = mixesWithOthers
    }

    public static let recording = AudioSessionPlan(
        playsOutput: false, allowsBluetoothOutput: false, allowsBluetoothInput: false, defaultToSpeaker: false, pinsPreferredInput: true)
    public static let monitorExperiment = AudioSessionPlan(
        playsOutput: true, allowsBluetoothOutput: true, allowsBluetoothInput: false, defaultToSpeaker: false, pinsPreferredInput: false)
    /// Records like `recording`, but other apps keep playing, such as a backing-track player on the same USB route
    /// (ShowRecorder #1486). This app plays nothing itself.
    public static let sharedRecording = AudioSessionPlan(
        playsOutput: false, allowsBluetoothOutput: false, allowsBluetoothInput: false, defaultToSpeaker: false,
        pinsPreferredInput: true, mixesWithOthers: true)
}
