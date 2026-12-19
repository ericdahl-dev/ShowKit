import AudioIO
import Foundation
import Synchronization

// The output tone sweep (#71): a quiet 1 kHz tone on one USB return at a time, so the person can say which returns
// reach the Mixer. It is opt-in, and the app warns first to turn the main fader down and watch the channel meters.
// Each tone fades in and out over 10 ms so moving between returns doesn't click. `ToneRenderer` runs on the real-time
// audio thread: it allocates nothing there and takes no locks (ADR 0002), and the return to play is one atomic.

/// What the sweep plays.
public struct ToneSweepPlan: Sendable, Equatable, Codable {
    public var frequency: Double
    public var levelDBFS: Double
    /// How long each fade in and out takes.
    public var rampMilliseconds: Double
    /// The USB returns to play, from 1, in order; nil for every return the device has.
    public var usbReturns: [Int]?

    public init(frequency: Double = 1_000, levelDBFS: Double = -24, rampMilliseconds: Double = 10, usbReturns: [Int]? = nil) {
        self.frequency = frequency
        self.levelDBFS = levelDBFS
        self.rampMilliseconds = rampMilliseconds
        self.usbReturns = usbReturns
    }

    /// The loudest level a plan may ask for. The tone goes to the Mixer's returns, so a mistake here mustn't be loud.
    public static let maximumLevelDBFS = -12.0

    /// The longest fade a plan may ask for. A fade's length in frames is an `Int`, so a finite but enormous ramp would
    /// trap in `rampFrames`; a second is far longer than any fade the sweep needs.
    public static let maximumRampMilliseconds = 1_000.0

    /// Whether the sweep will play this plan: a finite level no louder than `maximumLevelDBFS`, a finite frequency above
    /// 0 and a ramp from 0 to `maximumRampMilliseconds`. The frequency must also be below the device's Nyquist
    /// frequency, which `ToneSweep.run` checks once it knows the device's rate.
    public var isValid: Bool {
        levelDBFS.isFinite && levelDBFS <= Self.maximumLevelDBFS
            && frequency.isFinite && frequency > 0
            && rampMilliseconds.isFinite && rampMilliseconds >= 0 && rampMilliseconds <= Self.maximumRampMilliseconds
    }

    /// Whether the plan's tone can play at `sampleRate`: below its Nyquist frequency (half the rate). A rate of 0 or one
    /// that isn't finite plays nothing.
    public func plays(atSampleRate sampleRate: Double) -> Bool {
        sampleRate.isFinite && sampleRate > 0 && frequency < sampleRate / 2
    }

    /// The tone's peak sample.
    public var amplitude: Float { Float(pow(10, levelDBFS / 20)) }

    /// A fade's length in frames at `sampleRate`, at least 1.
    public func rampFrames(sampleRate: Double) -> Int {
        max(1, Int((rampMilliseconds / 1_000 * sampleRate).rounded()))
    }
}

/// Plays the plan's tone on one output channel at a time.
///
/// `play(usbReturn:)` and `stop()` may be called from any thread; the render picks the change up at its next frame.
/// Moving to another return fades the old one out, then the new one in. The tone's phase runs on across blocks.
public final class ToneRenderer: @unchecked Sendable {
    public let plan: ToneSweepPlan
    public let sampleRate: Double
    public let channelCount: Int

    /// The output channel to play, from 0; -1 for none. Set by any thread, read by the render.
    private let target = Atomic<Int>(-1)
    /// Set by the render at the end of every block: true once the tone is stopped and its fade is done, so the output is
    /// fully silent. True before the first block, when nothing has sounded.
    private let silent = Atomic<Bool>(true)

    /// The render's own state, touched only on the audio thread. Behind a pointer so it runs no exclusivity checks.
    private struct RenderState {
        /// Where in the cycle the tone is, from 0 to 1.
        var phase = 0.0
        /// The channel sounding now, from 0; -1 for none.
        var playing = -1
        /// How far into its fade the sounding channel is, from 0 (silent) to `rampFrames` (full level).
        var position = 0
    }

    private let state: UnsafeMutablePointer<RenderState>
    private let rampFrames: Int
    private let phaseStep: Double
    private let amplitude: Double

    public init(plan: ToneSweepPlan, sampleRate: Double, channelCount: Int) {
        precondition(sampleRate > 0)
        self.plan = plan
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        rampFrames = plan.rampFrames(sampleRate: sampleRate)
        phaseStep = plan.frequency / sampleRate
        amplitude = Double(plan.amplitude)
        state = .allocate(capacity: 1)
        state.initialize(to: RenderState())
    }

    deinit { state.deallocate() }

    /// Plays the tone on `usbReturn` (from 1), or nothing for nil. A return the device doesn't have plays nothing.
    ///
    /// Playing a return clears the silent flag before the new target is stored, so a poll right after this call (or a
    /// cancel that stops at once) never reads the silence of a block rendered before it and stops output while the next
    /// block fades in. Only the render sets the flag again, once its fade is done.
    public func play(usbReturn: Int?) {
        let channel = usbReturn.map { $0 - 1 } ?? -1
        let resolved = channel >= 0 && channel < channelCount ? channel : -1
        if resolved >= 0 { silent.store(false, ordering: .relaxed) }
        target.store(resolved, ordering: .relaxed)
    }

    /// Fades the tone out.
    public func stop() { play(usbReturn: nil) }

    /// Whether the last block rendered ended with the tone stopped and fully faded out.
    var isSilent: Bool { silent.load(ordering: .relaxed) }

    /// The output handler to start the device with.
    public var handler: AudioOutputHandler { Self.makeHandler(self) }

    /// A static function of a class with no actor isolation, so the handler carries none for Swift 6 to check on the
    /// audio thread. Never move this into @MainActor code.
    private static func makeHandler(_ renderer: ToneRenderer) -> AudioOutputHandler {
        { block in renderer.render(block) }
    }

    /// Fills one block. Real-time safe: no allocation, no locks.
    func render(_ block: AudioOutputBlock) {
        let target = target.load(ordering: .relaxed)
        var s = state.pointee
        for frame in 0..<block.frameCount {
            if s.playing != target {
                // Fade the old channel out; once silent, move to the new one, which starts fading in on this frame.
                if s.position > 0 { s.position -= 1 }
                if s.position == 0 { s.playing = target }
            }
            if s.playing == target, s.playing >= 0, s.position < rampFrames {
                s.position += 1
            }
            if s.playing >= 0, s.playing < block.channelCount, s.position > 0 {
                let gain = Double(s.position) / Double(rampFrames)
                block.channels[s.playing][frame] = Float(amplitude * gain * sin(2 * Double.pi * s.phase))
            }
            s.phase += phaseStep
            if s.phase >= 1 { s.phase -= 1 }
        }
        state.pointee = s
        silent.store(target < 0 && s.position == 0, ordering: .relaxed)
    }
}

/// The person's answer for one tone.
public enum ToneAnswer: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case heard
    case notHeard
    case skipped
}

/// One return's answer.
public struct ToneResult: Sendable, Equatable, Codable {
    /// The USB return, from 1.
    public var usbReturn: Int
    public var answer: ToneAnswer

    public init(usbReturn: Int, answer: ToneAnswer) {
        self.usbReturn = usbReturn
        self.answer = answer
    }
}

/// The whole sweep.
public struct ToneSweepResult: Sendable, Equatable, Codable {
    public var frequency: Double
    public var levelDBFS: Double
    public var sampleRate: Double
    /// One per return answered, in the order played. A canceled sweep holds the answers given before the cancel.
    public var results: [ToneResult]
    public var canceled: Bool

    public init(frequency: Double, levelDBFS: Double, sampleRate: Double, results: [ToneResult], canceled: Bool) {
        self.frequency = frequency
        self.levelDBFS = levelDBFS
        self.sampleRate = sampleRate
        self.results = results
        self.canceled = canceled
    }
}

/// Why the sweep couldn't play. The raw value is the reason code.
public enum ToneSweepProblem: String, Error, Sendable, Equatable, Hashable, Codable, CaseIterable {
    /// The device has no output channels.
    case noOutput
    /// Starting the device's output threw.
    case outputDidNotStart
    /// The plan can't be played safely: its level is above -12 dBFS or not a finite number, its frequency isn't a finite
    /// number above 0 and below the device's Nyquist frequency (or the device has no sample rate), or its ramp isn't
    /// from 0 to 1,000 ms.
    case invalidPlan
}

/// Runs the tone sweep.
public enum ToneSweep {
    /// Plays the plan's tone on each return in turn, each until `ask` returns the person's answer for it, then fades
    /// out and stops output. A plan that isn't valid (`ToneSweepPlan.isValid`), or whose frequency is at or above the
    /// device's Nyquist frequency, throws `invalidPlan` before anything starts.
    ///
    /// `ask` gets the USB return (from 1) and must return when its task is canceled. On cancel no further return is
    /// played, the answer being asked for is left out, and output still stops: it stops on every way out once started.
    /// Before it stops, the sweep waits for the renderer to finish the fade to silence, for up to `fadeTimeout`, so an
    /// output that renders late still ends without a click.
    public static func run(on device: any AudioOutputDevice, plan: ToneSweepPlan,
                           ask: @Sendable (Int) async -> ToneAnswer) async throws(ToneSweepProblem) -> ToneSweepResult {
        try await run(on: device, plan: plan, fadeTimeout: fadeTimeout, ask: ask)
    }

    /// The longest the sweep waits for the last fade before it stops output anyway, for an output that has stopped
    /// rendering. A device rendering in real time finishes the fade in the ramp's 10 ms.
    static let fadeTimeout = Duration.seconds(2)

    /// `run`, with the fade's timeout set by a test.
    static func run(on device: any AudioOutputDevice, plan: ToneSweepPlan, fadeTimeout: Duration,
                    ask: @Sendable (Int) async -> ToneAnswer) async throws(ToneSweepProblem) -> ToneSweepResult {
        guard plan.isValid, plan.plays(atSampleRate: device.sampleRate) else { throw .invalidPlan }
        let channelCount = device.outputChannelCount
        guard channelCount > 0 else { throw .noOutput }
        let returns = (plan.usbReturns ?? Array(1...channelCount)).filter { (1...channelCount).contains($0) }
        let renderer = ToneRenderer(plan: plan, sampleRate: device.sampleRate, channelCount: channelCount)
        do {
            try device.start(output: renderer.handler)
        } catch {
            throw .outputDidNotStart
        }
        defer { device.stopOutput() }

        var results: [ToneResult] = []
        var canceled = false
        for usbReturn in returns {
            if Task.isCancelled {
                canceled = true
                break
            }
            renderer.play(usbReturn: usbReturn)
            let answer = await ask(usbReturn)
            if Task.isCancelled {
                canceled = true
                break
            }
            results.append(ToneResult(usbReturn: usbReturn, answer: answer))
        }

        // Fade out before output stops, so it ends without a click: wait until the renderer says its output is silent,
        // or the timeout passes. The wait runs in an unstructured task, which doesn't inherit cancellation, so a
        // canceled sweep fades out too.
        renderer.stop()
        await Task {
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: fadeTimeout)
            while !renderer.isSilent, clock.now < deadline {
                try? await Task.sleep(for: .milliseconds(1))
            }
        }.value
        return ToneSweepResult(frequency: plan.frequency, levelDBFS: plan.levelDBFS, sampleRate: device.sampleRate,
                               results: results, canceled: canceled)
    }
}
