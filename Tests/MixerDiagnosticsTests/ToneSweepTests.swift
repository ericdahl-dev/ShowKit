import AudioIO
import Foundation
import Synchronization
import Testing

@testable import MixerDiagnostics

/// The output tone sweep (#71): a quiet 1 kHz tone on one USB return at a time, faded in and out over 10 ms, at 44.1,
/// 48, 88.2 and 96 kHz, and output always stopped at the end, canceled or not.
@Suite("Tone sweep")
struct ToneSweepTests {
    static let rates: [Double] = [44_100, 48_000, 88_200, 96_000]

    /// Pulls `frames` frames in blocks of uneven sizes, so phase has to carry across blocks, and joins them up.
    static func pull(_ device: FakeAudioDevice, frames: Int) -> [[Float]] {
        var out = Array(repeating: [Float](), count: device.outputChannelCount)
        let sizes = [37, 101, 256, 5, 512, 1]
        var index = 0
        while out[0].count < frames {
            let size = min(sizes[index % sizes.count], frames - out[0].count)
            index += 1
            for (c, samples) in device.pull(frameCount: size).enumerated() { out[c] += samples }
        }
        return out
    }

    /// The tone with a linear fade-in over `ramp` frames, from frame 0 of the sweep.
    static func expected(frame: Int, rate: Double, ramp: Int, plan: ToneSweepPlan = ToneSweepPlan()) -> Float {
        let gain = min(1, Double(frame + 1) / Double(ramp))
        return Float(Double(plan.amplitude) * gain * sin(2 * Double.pi * plan.frequency * Double(frame) / rate))
    }

    @Test("The plan: 1 kHz at -24 dBFS, with 10 ms ramps in frames at the device's rate",
          arguments: zip(rates, [441, 480, 882, 960]))
    func plan(rate: Double, ramp: Int) throws {
        let plan = ToneSweepPlan()
        #expect(plan.frequency == 1_000 && plan.levelDBFS == -24 && plan.rampMilliseconds == 10)
        #expect(abs(plan.amplitude - 0.0630957) < 1e-6)
        #expect(plan.rampFrames(sampleRate: rate) == ramp)
        #expect(try JSONDecoder().decode(ToneSweepPlan.self, from: JSONEncoder().encode(plan)) == plan)
    }

    @Test("The tone fades in over the ramp, then plays at 1 kHz with its phase running on across blocks", arguments: rates)
    func fadeInAndFrequency(rate: Double) throws {
        let device = FakeAudioDevice(inputChannelCount: 0, outputChannelCount: 3, sampleRate: rate)
        let renderer = ToneRenderer(plan: ToneSweepPlan(), sampleRate: rate, channelCount: 3)
        try device.start(output: renderer.handler)
        renderer.play(usbReturn: 2)
        let ramp = ToneSweepPlan().rampFrames(sampleRate: rate)
        let out = Self.pull(device, frames: Int(rate / 10))
        for frame in out[1].indices {
            #expect(abs(out[1][frame] - Self.expected(frame: frame, rate: rate, ramp: ramp)) < 1e-4, "frame \(frame)")
        }
        #expect(out[0].allSatisfy { $0 == 0 } && out[2].allSatisfy { $0 == 0 })
        // One cycle is rate / 1000 frames: the tone repeats after it, once the fade is done.
        let period = Int(rate / 1_000 * 10)  // Ten cycles: a whole number of frames at all four rates.
        #expect(abs(out[1][ramp + period] - out[1][ramp]) < 1e-4)
        #expect(abs((out[1].max() ?? 0) - ToneSweepPlan().amplitude) < 1e-3)
    }

    @Test("Moving to another return fades the old one out first, then the new one in", arguments: rates)
    func switchChannels(rate: Double) throws {
        let device = FakeAudioDevice(inputChannelCount: 0, outputChannelCount: 2, sampleRate: rate)
        let renderer = ToneRenderer(plan: ToneSweepPlan(), sampleRate: rate, channelCount: 2)
        try device.start(output: renderer.handler)
        let ramp = ToneSweepPlan().rampFrames(sampleRate: rate)
        renderer.play(usbReturn: 1)
        _ = Self.pull(device, frames: 2 * ramp)
        renderer.play(usbReturn: 2)
        let out = Self.pull(device, frames: 3 * ramp)
        #expect(out[0][..<(ramp / 2)].contains { $0 != 0 })
        #expect(out[0][ramp...].allSatisfy { $0 == 0 })
        // The new return starts on the frame the old one falls silent.
        #expect(out[1][..<(ramp - 1)].allSatisfy { $0 == 0 })
        #expect(abs((out[1][(2 * ramp)...].max() ?? 0) - ToneSweepPlan().amplitude) < 1e-3)
    }

    @Test("Stopping fades the tone out, then every return is silent", arguments: rates)
    func stopFadesOut(rate: Double) throws {
        let device = FakeAudioDevice(inputChannelCount: 0, outputChannelCount: 1, sampleRate: rate)
        let renderer = ToneRenderer(plan: ToneSweepPlan(), sampleRate: rate, channelCount: 1)
        try device.start(output: renderer.handler)
        let ramp = ToneSweepPlan().rampFrames(sampleRate: rate)
        renderer.play(usbReturn: 1)
        _ = Self.pull(device, frames: 2 * ramp)
        renderer.stop()
        let out = Self.pull(device, frames: 2 * ramp)
        let peakAfterHalf = out[0][(ramp / 2)..<ramp].map(abs).max() ?? 0
        #expect(peakAfterHalf <= ToneSweepPlan().amplitude * 0.51)
        #expect(out[0][ramp...].allSatisfy { $0 == 0 })
    }

    @Test("A return the device doesn't have plays nothing")
    func missingReturn() throws {
        let device = FakeAudioDevice(inputChannelCount: 0, outputChannelCount: 2)
        let renderer = ToneRenderer(plan: ToneSweepPlan(), sampleRate: 48_000, channelCount: 2)
        try device.start(output: renderer.handler)
        renderer.play(usbReturn: 5)
        #expect(Self.pull(device, frames: 2_000).allSatisfy { $0.allSatisfy { $0 == 0 } })
    }

    /// What `ask` saw: the return it was asked about and the channel that was sounding then.
    final class Asked: Sendable {
        let seen = Mutex<[(asked: Int, sounding: Int?)]>([])
        var all: [(asked: Int, sounding: Int?)] { seen.withLock { $0 } }
    }

    /// The output channel (from 1) with the most energy in `out`; nil when all are silent.
    static func sounding(_ out: [[Float]]) -> Int? {
        let energies = out.map { $0.reduce(0) { $0 + $1 * $1 } }
        guard let best = energies.indices.max(by: { energies[$0] < energies[$1] }), energies[best] > 0 else { return nil }
        return best + 1
    }

    @Test("The sweep plays each return in turn until the person answers, then stops output", arguments: rates)
    func sweep(rate: Double) async throws {
        let device = FakeAudioDevice(inputChannelCount: 0, outputChannelCount: 4, sampleRate: rate)
        let asked = Asked()
        let answers: [Int: ToneAnswer] = [1: .heard, 2: .notHeard, 3: .skipped, 4: .heard]
        // Nothing pulls once the last answer is in, so the fade never finishes: a short timeout keeps the test quick.
        let result = try await ToneSweep.run(on: device, plan: ToneSweepPlan(), fadeTimeout: .milliseconds(20)) { usbReturn in
            #expect(device.isOutputRunning)
            let out = Self.pull(device, frames: Int(rate / 20))
            asked.seen.withLock { $0.append((usbReturn, Self.sounding(out))) }
            return answers[usbReturn]!
        }
        #expect(asked.all.map(\.asked) == [1, 2, 3, 4])
        #expect(asked.all.map(\.sounding) == [1, 2, 3, 4])
        #expect(result.results == [
            ToneResult(usbReturn: 1, answer: .heard), ToneResult(usbReturn: 2, answer: .notHeard),
            ToneResult(usbReturn: 3, answer: .skipped), ToneResult(usbReturn: 4, answer: .heard),
        ])
        #expect(result.sampleRate == rate && !result.canceled)
        #expect(!device.isOutputRunning)
        #expect(try JSONDecoder().decode(ToneSweepResult.self, from: JSONEncoder().encode(result)) == result)
    }

    @Test("A plan's returns: only those the device has, in the plan's order")
    func chosenReturns() async throws {
        let device = FakeAudioDevice(inputChannelCount: 0, outputChannelCount: 4)
        let plan = ToneSweepPlan(usbReturns: [3, 9, 1])
        // Nothing renders, so the fade is never seen to finish: a short timeout keeps the test quick.
        let result = try await ToneSweep.run(on: device, plan: plan, fadeTimeout: .milliseconds(20)) { _ in .heard }
        #expect(result.results.map(\.usbReturn) == [3, 1])
    }

    @Test("A canceled sweep asks no more, keeps the answers it had, and stops output", arguments: rates)
    func cancel(rate: Double) async throws {
        let device = FakeAudioDevice(inputChannelCount: 0, outputChannelCount: 4, sampleRate: rate)
        let task = Task {
            // Nothing renders, so the fade is never seen to finish: a short timeout keeps the test quick.
            try await ToneSweep.run(on: device, plan: ToneSweepPlan(), fadeTimeout: .milliseconds(20)) { usbReturn in
                if usbReturn == 2 {
                    // The person taps Stop while the second tone plays: the wait for their answer ends at once.
                    withUnsafeCurrentTask { $0?.cancel() }
                    try? await Task.sleep(for: .seconds(60))
                }
                return .heard
            }
        }
        let result = try await task.value
        #expect(result.results == [ToneResult(usbReturn: 1, answer: .heard)])
        #expect(result.canceled)
        #expect(!device.isOutputRunning)
    }

    /// An output whose handler is called only by its own puller, slower than real time (64 frames every 5 ms, about
    /// 12,800 frames a second, so a 10 ms fade takes several times longer than at the device's rate). It keeps only the
    /// frames its handler really rendered: none after output stops.
    final class SlowOutput: AudioOutputDevice {
        let name = "Slow"
        let outputChannelCount: Int
        let sampleRate: Double
        private let inner: FakeAudioDevice
        private let frames: Mutex<[[Float]]>
        private let done = Atomic<Bool>(false)

        init(channels: Int, rate: Double) {
            outputChannelCount = channels
            sampleRate = rate
            inner = FakeAudioDevice(inputChannelCount: 0, outputChannelCount: channels, sampleRate: rate)
            frames = Mutex(Array(repeating: [], count: channels))
        }

        var isOutputRunning: Bool { inner.isOutputRunning }
        /// What the handler rendered, `[channel][frame]`.
        var rendered: [[Float]] { frames.withLock { $0 } }

        func start(output handler: @escaping AudioOutputHandler) throws {
            try inner.start(output: { [self] block in
                handler(block)
                frames.withLock { out in
                    for c in 0..<block.channelCount {
                        out[c] += UnsafeBufferPointer(start: block.channels[c], count: block.frameCount)
                    }
                }
            })
        }

        func stopOutput() { inner.stopOutput() }

        /// Pulls until `finish()`.
        func startPulling() -> Task<Void, Never> {
            Task.detached { [self] in
                while !done.load(ordering: .relaxed) {
                    _ = inner.pull(frameCount: 64)
                    try? await Task.sleep(for: .milliseconds(5))
                }
            }
        }

        func finish() { done.store(true, ordering: .relaxed) }
    }

    /// Each channel's last sound is the end of a whole fade, so its last frames are at the fade's lowest gains, and it
    /// rendered silence after that before output stopped.
    static func expectFadedToSilence(_ rendered: [[Float]], rate: Double) {
        let ramp = ToneSweepPlan().rampFrames(sampleRate: rate)
        var sounded = false
        for (c, channel) in rendered.enumerated() {
            guard let last = channel.lastIndex(where: { $0 != 0 }) else { continue }
            sounded = true
            // The last ten frames of a fade have gains of at most 10 / ramp.
            let tail = channel[max(0, last - 9)...last].map(abs).max() ?? 0
            #expect(tail <= ToneSweepPlan().amplitude * 10 / Float(ramp) + 1e-6, "channel \(c + 1)")
            #expect(channel.count > last + 1, "channel \(c + 1) rendered silence before output stopped")
        }
        #expect(sounded)
    }

    @Test("The sweep's last tone fades all the way to silence before output stops", arguments: rates)
    func fadeBeforeStop(rate: Double) async throws {
        let device = SlowOutput(channels: 2, rate: rate)
        let puller = device.startPulling()
        let result = try await ToneSweep.run(on: device, plan: ToneSweepPlan()) { _ in
            try? await Task.sleep(for: .milliseconds(100))
            return .heard
        }
        #expect(!device.isOutputRunning)
        device.finish()
        await puller.value
        #expect(result.results.map(\.usbReturn) == [1, 2] && !result.canceled)
        Self.expectFadedToSilence(device.rendered, rate: rate)
    }

    @Test("A canceled sweep still fades to silence, then stops output", arguments: rates)
    func cancelFadesOut(rate: Double) async throws {
        let device = SlowOutput(channels: 2, rate: rate)
        let puller = device.startPulling()
        let task = Task {
            try await ToneSweep.run(on: device, plan: ToneSweepPlan()) { usbReturn in
                try? await Task.sleep(for: .milliseconds(100))
                if usbReturn == 2 {
                    // The person taps Stop while the second tone plays.
                    withUnsafeCurrentTask { $0?.cancel() }
                    try? await Task.sleep(for: .seconds(60))
                }
                return .heard
            }
        }
        let result = try await task.value
        #expect(!device.isOutputRunning)
        device.finish()
        await puller.value
        #expect(result.results == [ToneResult(usbReturn: 1, answer: .heard)] && result.canceled)
        Self.expectFadedToSilence(device.rendered, rate: rate)
    }

    @Test("A device with no outputs: nothing starts")
    func noOutputs() async {
        let device = FakeAudioDevice(inputChannelCount: 2, outputChannelCount: 0)
        await #expect(throws: ToneSweepProblem.noOutput) {
            try await ToneSweep.run(on: device, plan: ToneSweepPlan()) { _ in .heard }
        }
        #expect(!device.isOutputRunning)
    }

    /// An output that fails to start.
    final class FailingOutput: AudioOutputDevice {
        struct Refused: Error {}
        let name = "Refuses"
        let outputChannelCount = 2
        let sampleRate = 48_000.0
        func start(output: @escaping AudioOutputHandler) throws { throw Refused() }
        func stopOutput() {}
    }

    @Test("Output that won't start: its problem, and no one is asked")
    func outputDidNotStart() async {
        let asked = Asked()
        await #expect(throws: ToneSweepProblem.outputDidNotStart) {
            try await ToneSweep.run(on: FailingOutput(), plan: ToneSweepPlan()) { usbReturn in
                asked.seen.withLock { $0.append((usbReturn, nil)) }
                return .heard
            }
        }
        #expect(asked.all.isEmpty)
    }

    /// An output that counts its starts and renders nothing.
    final class CountingOutput: AudioOutputDevice {
        let name = "Counts"
        let outputChannelCount = 2
        let sampleRate = 48_000.0
        private let count = Atomic<Int>(0)
        var starts: Int { count.load(ordering: .relaxed) }
        func start(output: @escaping AudioOutputHandler) throws { count.add(1, ordering: .relaxed) }
        func stopOutput() {}
    }

    static let invalidPlans: [ToneSweepPlan] = [
        ToneSweepPlan(levelDBFS: .nan), ToneSweepPlan(levelDBFS: .infinity), ToneSweepPlan(levelDBFS: -.infinity),
        ToneSweepPlan(levelDBFS: -11.9), ToneSweepPlan(levelDBFS: 0), ToneSweepPlan(levelDBFS: 6),
        ToneSweepPlan(frequency: .nan), ToneSweepPlan(frequency: .infinity), ToneSweepPlan(frequency: 0),
        ToneSweepPlan(frequency: -1_000),
        ToneSweepPlan(rampMilliseconds: -1), ToneSweepPlan(rampMilliseconds: .nan), ToneSweepPlan(rampMilliseconds: .infinity),
    ]

    @Test("A plan louder than -12 dBFS, or with a frequency or ramp that can't play, is refused: nothing starts or renders",
          arguments: invalidPlans)
    func invalidPlan(plan: ToneSweepPlan) async {
        let device = CountingOutput()
        let asked = Asked()
        await #expect(throws: ToneSweepProblem.invalidPlan) {
            try await ToneSweep.run(on: device, plan: plan) { usbReturn in
                asked.seen.withLock { $0.append((usbReturn, nil)) }
                return .heard
            }
        }
        #expect(device.starts == 0)
        #expect(asked.all.isEmpty)
    }

    @Test("-12 dBFS, the loudest allowed, and a ramp of 0 ms both play")
    func loudestPlan() async throws {
        for plan in [ToneSweepPlan(levelDBFS: -12), ToneSweepPlan(rampMilliseconds: 0)] {
            let device = CountingOutput()
            let result = try await ToneSweep.run(on: device, plan: plan, fadeTimeout: .milliseconds(20)) { _ in .heard }
            #expect(device.starts == 1 && result.results.count == 2)
        }
    }

    @Test("Playing a return clears the silent flag at once, before any block renders, so a poll or a cancel right after it waits for the fade")
    func playClearsSilence() {
        let device = FakeAudioDevice(inputChannelCount: 0, outputChannelCount: 2, sampleRate: 48_000)
        let renderer = ToneRenderer(plan: ToneSweepPlan(), sampleRate: 48_000, channelCount: 2)
        try? device.start(output: renderer.handler)
        _ = device.pull(frameCount: 64)
        #expect(renderer.isSilent)

        renderer.play(usbReturn: 1)
        #expect(!renderer.isSilent, "a poll right after play must not read the last block's silence")
        renderer.stop()
        #expect(!renderer.isSilent, "stopped before any block rendered: not yet known to be silent")

        _ = device.pull(frameCount: 64)
        #expect(renderer.isSilent, "nothing had sounded, so the next block ends silent")

        renderer.play(usbReturn: 2)
        _ = device.pull(frameCount: 64)
        renderer.stop()
        #expect(!renderer.isSilent, "still fading out")
        _ = device.pull(frameCount: ToneSweepPlan().rampFrames(sampleRate: 48_000) + 64)
        #expect(renderer.isSilent)
    }

    @Test("Stopping when nothing plays leaves the output silent")
    func stopWhenSilent() {
        let renderer = ToneRenderer(plan: ToneSweepPlan(), sampleRate: 48_000, channelCount: 2)
        renderer.stop()
        renderer.play(usbReturn: nil)
        renderer.play(usbReturn: 9)
        #expect(renderer.isSilent)
    }

    @Test("A ramp longer than 1 second is refused, however finite", arguments: [1_000.5, 2_000, 1e12, Double.greatestFiniteMagnitude])
    func enormousRamp(ramp: Double) async {
        #expect(!ToneSweepPlan(rampMilliseconds: ramp).isValid)
        let device = CountingOutput()
        await #expect(throws: ToneSweepProblem.invalidPlan) {
            try await ToneSweep.run(on: device, plan: ToneSweepPlan(rampMilliseconds: ramp)) { _ in .heard }
        }
        #expect(device.starts == 0)
    }

    @Test("A ramp of exactly 1 second plays")
    func longestRamp() {
        #expect(ToneSweepPlan.maximumRampMilliseconds == 1_000)
        #expect(ToneSweepPlan(rampMilliseconds: 1_000).isValid)
    }

    @Test("A tone at or above the device's Nyquist frequency is refused before anything starts", arguments: rates)
    func nyquist(rate: Double) async throws {
        for frequency in [rate / 2, rate / 2 + 1, rate] {
            let device = FakeAudioDevice(inputChannelCount: 0, outputChannelCount: 2, sampleRate: rate)
            let asked = Asked()
            await #expect(throws: ToneSweepProblem.invalidPlan) {
                try await ToneSweep.run(on: device, plan: ToneSweepPlan(frequency: frequency)) { usbReturn in
                    asked.seen.withLock { $0.append((usbReturn, nil)) }
                    return .heard
                }
            }
            #expect(!device.isOutputRunning && asked.all.isEmpty)
        }
        // Just below Nyquist still plays.
        let device = CountingOutput()
        let below = try await ToneSweep.run(on: device, plan: ToneSweepPlan(frequency: device.sampleRate / 2 - 1),
                                            fadeTimeout: .milliseconds(20)) { _ in .heard }
        #expect(device.starts == 1 && below.results.count == 2)
    }

    @Test("A device that reports no sample rate is refused, not trapped on")
    func zeroRate() async {
        let device = FakeAudioDevice(inputChannelCount: 0, outputChannelCount: 2, sampleRate: 0)
        await #expect(throws: ToneSweepProblem.invalidPlan) {
            try await ToneSweep.run(on: device, plan: ToneSweepPlan()) { _ in .heard }
        }
        #expect(!device.isOutputRunning)
    }

    @Test("Answers and problems have stable codes")
    func codes() {
        #expect(ToneAnswer.allCases.map(\.rawValue) == ["heard", "notHeard", "skipped"])
        #expect(ToneSweepProblem.allCases.map(\.rawValue) == ["noOutput", "outputDidNotStart", "invalidPlan"])
    }
}
