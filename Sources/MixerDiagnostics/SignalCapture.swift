import AudioIO
import Foundation

// The signal capture check (#71): a few seconds of input from the interface, summed up per USB Channel as peak and
// RMS level, clipped samples and whether there is any signal, with the dropouts the stream had. `SignalCapture`
// receives blocks on the real-time audio thread, so it allocates nothing there and takes no locks (ADR 0002); the
// summary, with its logarithms, is made afterwards on any thread.

/// What counts as signal, clipping and a dropout.
public struct CaptureSettings: Sendable, Equatable {
    /// A sample this far from zero, either sign, counts as clipped. Just below 1.0: an int24 interface's largest
    /// positive sample is 1.0 less one step.
    public var clipLevel: Float
    /// A channel whose peak reaches this has signal.
    public var signalThresholdDBFS: Double
    /// A break in the stream longer than this is a dropout: 50 ms, as ShowRecorder's Capture counts a gap in a Take, so
    /// the check and a recording agree.
    public var dropoutThresholdSeconds: Double

    public init(clipLevel: Float = 0.999, signalThresholdDBFS: Double = -60, dropoutThresholdSeconds: Double = 0.05) {
        self.clipLevel = clipLevel
        self.signalThresholdDBFS = signalThresholdDBFS
        self.dropoutThresholdSeconds = dropoutThresholdSeconds
    }

    public static let standard = CaptureSettings()
}

/// One USB Channel's levels over the capture.
public struct ChannelSignal: Sendable, Equatable, Codable {
    /// The USB Channel's number, from 1.
    public var usbChannel: Int
    /// The highest sample, in dBFS; nil for silence (JSON has no -inf).
    public var peakDBFS: Double?
    /// The RMS level over the capture, in dBFS; nil for silence.
    public var rmsDBFS: Double?
    public var clippedSamples: Int
    /// Whether the peak reached the signal threshold.
    public var hasSignal: Bool

    public init(usbChannel: Int, peakDBFS: Double?, rmsDBFS: Double?, clippedSamples: Int, hasSignal: Bool) {
        self.usbChannel = usbChannel
        self.peakDBFS = peakDBFS
        self.rmsDBFS = rmsDBFS
        self.clippedSamples = clippedSamples
        self.hasSignal = hasSignal
    }
}

/// The whole capture, summed up.
public struct CaptureSummary: Sendable, Equatable, Codable {
    public var sampleRate: Double
    /// The USB Channels the capture expected.
    public var channelCount: Int
    /// Frames received, over every block.
    public var frames: Int
    public var blocks: Int
    /// Breaks in the stream: blocks whose host time came later than the previous block's end by more than the dropout
    /// threshold (50 ms).
    public var dropouts: Int
    /// The frames those breaks left out, from the host time.
    public var droppedFrames: Int
    /// Blocks with another channel count than `channelCount`.
    public var channelCountMismatches: Int
    /// One per USB Channel, in order.
    public var channels: [ChannelSignal]

    public init(sampleRate: Double, channelCount: Int, frames: Int, blocks: Int, dropouts: Int, droppedFrames: Int,
                channelCountMismatches: Int, channels: [ChannelSignal]) {
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.frames = frames
        self.blocks = blocks
        self.dropouts = dropouts
        self.droppedFrames = droppedFrames
        self.channelCountMismatches = channelCountMismatches
        self.channels = channels
    }
}

/// Collects input blocks for the capture summary.
///
/// Pass `handler` to the device's `start(input:)`. `receive(_:)` runs on the real-time thread: its storage is allocated
/// once, here, and it takes no locks. Call `summary()` only after the device's `stop()` has returned, so no block is
/// being received while it reads.
public final class SignalCapture: @unchecked Sendable {
    public let channelCount: Int
    public let sampleRate: Double
    public let hostTicksPerSecond: Double
    public let settings: CaptureSettings

    /// The counters, touched only by `receive` until the device stops. Behind a pointer so the audio thread runs no
    /// exclusivity checks.
    private struct Counters {
        var frames = 0
        var blocks = 0
        var dropouts = 0
        var droppedFrames = 0
        var mismatches = 0
        /// The previous block's host time and length; a host time of 0 means none.
        var lastHostTime: UInt64 = 0
        var lastFrameCount = 0
    }

    private let counters: UnsafeMutablePointer<Counters>
    private let peaks: UnsafeMutablePointer<Float>
    private let sumsOfSquares: UnsafeMutablePointer<Double>
    private let channelFrames: UnsafeMutablePointer<Int>
    private let clipped: UnsafeMutablePointer<Int>
    /// The dropout threshold in frames, worked out once here: a gap must be longer than this.
    private let dropoutThresholdFrames: Int

    /// - Parameter hostTicksPerSecond: how many host-time ticks make a second on this device (24 MHz on Apple
    ///   silicon), to turn a block's host time into frames.
    public init(channelCount: Int, sampleRate: Double, hostTicksPerSecond: Double, settings: CaptureSettings = .standard) {
        precondition(channelCount >= 0 && sampleRate > 0 && hostTicksPerSecond > 0)
        self.channelCount = channelCount
        self.sampleRate = sampleRate
        self.hostTicksPerSecond = hostTicksPerSecond
        self.settings = settings
        dropoutThresholdFrames = Int(sampleRate * settings.dropoutThresholdSeconds)
        counters = .allocate(capacity: 1)
        counters.initialize(to: Counters())
        let capacity = max(channelCount, 1)
        peaks = .allocate(capacity: capacity)
        peaks.initialize(repeating: 0, count: capacity)
        sumsOfSquares = .allocate(capacity: capacity)
        sumsOfSquares.initialize(repeating: 0, count: capacity)
        channelFrames = .allocate(capacity: capacity)
        channelFrames.initialize(repeating: 0, count: capacity)
        clipped = .allocate(capacity: capacity)
        clipped.initialize(repeating: 0, count: capacity)
    }

    deinit {
        counters.deallocate()
        peaks.deallocate()
        sumsOfSquares.deallocate()
        channelFrames.deallocate()
        clipped.deallocate()
    }

    /// Host-time ticks per second from the Mach timebase (`mach_timebase_info`'s numerator and denominator, where a
    /// tick is numerator / denominator nanoseconds): 24 MHz on Apple silicon (125 / 3), 1 GHz on Intel (1 / 1). Nil for
    /// a timebase with a 0 in it.
    public static func hostTicksPerSecond(timebaseNumerator numerator: UInt32, denominator: UInt32) -> Double? {
        guard numerator > 0, denominator > 0 else { return nil }
        return 1e9 * Double(denominator) / Double(numerator)
    }

    /// The input handler to start the device with.
    public var handler: AudioInputHandler { Self.makeHandler(self) }

    /// A static function of a class with no actor isolation, so the handler carries none for Swift 6 to check on the
    /// audio thread. Never move this into @MainActor code.
    private static func makeHandler(_ capture: SignalCapture) -> AudioInputHandler {
        { block in capture.receive(block) }
    }

    /// Takes one block. Real-time safe: no allocation, no locks.
    public func receive(_ block: AudioBlock) {
        let frames = block.frameCount
        countTime(of: block)
        counters.pointee.frames += frames
        counters.pointee.blocks += 1
        if block.channelCount != channelCount { counters.pointee.mismatches += 1 }

        let clipLevel = settings.clipLevel
        for c in 0..<min(block.channelCount, channelCount) {
            let samples = block.channels[c]
            var peak = peaks[c]
            var sum = 0.0
            var clips = 0
            for f in 0..<frames {
                let sample = samples[f]
                let size = abs(sample)
                if size > peak { peak = size }
                if size >= clipLevel { clips += 1 }
                sum += Double(sample) * Double(sample)
            }
            peaks[c] = peak
            sumsOfSquares[c] += sum
            channelFrames[c] += frames
            clipped[c] += clips
        }
    }

    /// Notes a dropout when this block starts later than the previous one ended, by more frames than the dropout
    /// threshold, as ShowRecorder's Capture does. The expected time comes from the previous block's own host time, so
    /// rounding never adds up over a long run. A block without a host time (0), or one earlier than the previous, is
    /// never a dropout.
    private func countTime(of block: AudioBlock) {
        let last = counters.pointee.lastHostTime
        let lastFrames = counters.pointee.lastFrameCount
        counters.pointee.lastHostTime = block.hostTime
        counters.pointee.lastFrameCount = block.frameCount
        guard last != 0, block.hostTime > last, lastFrames > 0 else { return }
        let elapsedFrames = Double(block.hostTime - last) / hostTicksPerSecond * sampleRate
        let gap = Int((elapsedFrames - Double(lastFrames)).rounded())
        guard gap > dropoutThresholdFrames else { return }
        counters.pointee.dropouts += 1
        counters.pointee.droppedFrames += gap
    }

    /// The capture so far. Call only after the device's `stop()` has returned.
    public func summary() -> CaptureSummary {
        let counts = counters.pointee
        let channels = (0..<channelCount).map { c -> ChannelSignal in
            let peak = Double(peaks[c])
            let meanSquare = channelFrames[c] > 0 ? sumsOfSquares[c] / Double(channelFrames[c]) : 0
            let peakDBFS = Self.decibels(amplitude: peak)
            return ChannelSignal(usbChannel: c + 1, peakDBFS: peakDBFS,
                                 rmsDBFS: meanSquare > 0 && meanSquare.isFinite ? 10 * log10(meanSquare) : nil, clippedSamples: clipped[c],
                                 hasSignal: (peakDBFS ?? -.infinity) >= settings.signalThresholdDBFS)
        }
        return CaptureSummary(sampleRate: sampleRate, channelCount: channelCount, frames: counts.frames, blocks: counts.blocks,
                              dropouts: counts.dropouts, droppedFrames: counts.droppedFrames,
                              channelCountMismatches: counts.mismatches, channels: channels)
    }

    /// dBFS of an amplitude; nil for silence, and for anything not finite, so the summary always encodes.
    private static func decibels(amplitude: Double) -> Double? {
        guard amplitude > 0, amplitude.isFinite else { return nil }
        return 20 * log10(amplitude)
    }
}
