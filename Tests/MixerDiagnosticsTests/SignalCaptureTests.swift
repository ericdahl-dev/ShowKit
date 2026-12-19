import AudioIO
import Foundation
import Testing

@testable import MixerDiagnostics

/// The signal capture summary (#71): levels, clipping and dropouts per USB Channel, from blocks as an interface
/// delivers them, at 44.1, 48, 88.2 and 96 kHz.
@Suite("Signal capture")
struct SignalCaptureTests {
    static let rates: [Double] = [44_100, 48_000, 88_200, 96_000]
    /// Apple silicon's host clock.
    static let ticks: Double = 24_000_000

    /// The host time of frame `frame` at `rate`, as a device stamps a block that starts there.
    static func hostTime(frame: Int, rate: Double, start: UInt64 = 1_000_000) -> UInt64 {
        start + UInt64((Double(frame) / rate * ticks).rounded())
    }

    /// Delivers `blocks` blocks of `frames` frames, made by `sample(channel, frame)`, with host times that run on
    /// without a break except for the block indexes in `skipping`, which are left out as a dropout would.
    static func deliver(to device: FakeAudioDevice, rate: Double, blocks: Int, frames: Int = 256, channels: Int,
                        skipping: Set<Int> = [], sample: (Int, Int) -> Float) {
        for block in 0..<blocks where !skipping.contains(block) {
            let first = block * frames
            let samples = (0..<channels).map { c in (0..<frames).map { sample(c, first + $0) } }
            device.deliver(samples, hostTime: hostTime(frame: first, rate: rate))
        }
    }

    static func capture(_ device: FakeAudioDevice, rate: Double, channels: Int) throws -> SignalCapture {
        let capture = SignalCapture(channelCount: channels, sampleRate: rate, hostTicksPerSecond: ticks)
        try device.start(input: capture.handler)
        return capture
    }

    @Test("A sine's peak and RMS in dBFS, per USB Channel", arguments: rates)
    func levels(rate: Double) throws {
        let device = FakeAudioDevice(inputChannelCount: 2, sampleRate: rate)
        let capture = try Self.capture(device, rate: rate, channels: 2)
        // Channel 1: a 1 kHz sine at half scale. Channel 2: a quarter-scale one.
        Self.deliver(to: device, rate: rate, blocks: 40, channels: 2) { c, f in
            Float((c == 0 ? 0.5 : 0.25) * sin(2 * Double.pi * 1_000 * Double(f) / rate))
        }
        device.stop()
        let summary = capture.summary()
        #expect(summary.sampleRate == rate && summary.channelCount == 2)
        #expect(summary.frames == 40 * 256 && summary.blocks == 40)
        #expect(summary.dropouts == 0 && summary.droppedFrames == 0 && summary.channelCountMismatches == 0)
        #expect(summary.channels.map(\.usbChannel) == [1, 2])
        let first = summary.channels[0], second = summary.channels[1]
        #expect(abs(try #require(first.peakDBFS) - -6.02) < 0.05)
        #expect(abs(try #require(first.rmsDBFS) - -9.03) < 0.05)
        #expect(abs(try #require(second.peakDBFS) - -12.04) < 0.05)
        #expect(first.hasSignal && second.hasSignal)
        #expect(first.clippedSamples == 0)
    }

    @Test("Silence has no dBFS (nil, never -inf), no signal, and encodes to JSON", arguments: rates)
    func silence(rate: Double) throws {
        let device = FakeAudioDevice(inputChannelCount: 1, sampleRate: rate)
        let capture = try Self.capture(device, rate: rate, channels: 1)
        Self.deliver(to: device, rate: rate, blocks: 4, channels: 1) { _, _ in 0 }
        device.stop()
        let summary = capture.summary()
        let channel = summary.channels[0]
        #expect(channel.peakDBFS == nil && channel.rmsDBFS == nil && !channel.hasSignal)
        let data = try JSONEncoder().encode(summary)
        #expect(try JSONDecoder().decode(CaptureSummary.self, from: data) == summary)
    }

    @Test("A signal below the threshold is no signal; one above it is")
    func signalThreshold() throws {
        let device = FakeAudioDevice(inputChannelCount: 2)
        let capture = try Self.capture(device, rate: 48_000, channels: 2)
        // -70 dBFS and -50 dBFS.
        device.deliver([[0.000316, -0.000316], [0.00316, -0.00316]], hostTime: 0)
        device.stop()
        #expect(capture.summary().channels.map(\.hasSignal) == [false, true])
    }

    @Test("Samples at full scale are counted as clipped, either sign")
    func clipping() throws {
        let device = FakeAudioDevice(inputChannelCount: 1)
        let capture = try Self.capture(device, rate: 48_000, channels: 1)
        // An int24 interface's largest positive sample is just below 1.0.
        device.deliver([[0.5, 0.99999988, -1.0, 1.0, 0.99]])
        device.stop()
        #expect(capture.summary().channels[0].clippedSamples == 3)
    }

    @Test("A long run with exact host times has no dropouts", arguments: rates)
    func noFalseDropouts(rate: Double) throws {
        let device = FakeAudioDevice(inputChannelCount: 1, sampleRate: rate)
        let capture = try Self.capture(device, rate: rate, channels: 1)
        Self.deliver(to: device, rate: rate, blocks: 4_000, frames: 160, channels: 1) { _, _ in 0.1 }
        device.stop()
        let summary = capture.summary()
        #expect(summary.blocks == 4_000)
        #expect(summary.dropouts == 0 && summary.droppedFrames == 0)
    }

    @Test("Missing blocks longer than 50 ms are dropouts, with the frames they held", arguments: rates)
    func dropouts(rate: Double) throws {
        let device = FakeAudioDevice(inputChannelCount: 1, sampleRate: rate)
        let capture = try Self.capture(device, rate: rate, channels: 1)
        // 20 blocks missing from 10 and 25 from 50: 5,120 and 6,400 frames, over 50 ms even at 96 kHz (4,800 frames).
        let skipping = Set(10..<30).union(50..<75)
        Self.deliver(to: device, rate: rate, blocks: 100, channels: 1, skipping: skipping) { _, _ in 0.1 }
        device.stop()
        let summary = capture.summary()
        #expect(summary.dropouts == 2)
        #expect(summary.droppedFrames == 45 * 256)
        #expect(summary.blocks == 55 && summary.frames == 55 * 256)
    }

    /// ShowRecorder's Capture counts a gap as a dropout only when it is over 50 ms: these many frames at each rate.
    static let fiftyMilliseconds = zip(rates, [2_205, 2_400, 4_410, 4_800])

    /// Delivers ten blocks of 256 frames, then ten more after a gap of `gap` frames, and returns the summary.
    static func summary(afterGap gap: Int, rate: Double) throws -> CaptureSummary {
        let device = FakeAudioDevice(inputChannelCount: 1, sampleRate: rate)
        let capture = try Self.capture(device, rate: rate, channels: 1)
        for block in 0..<20 {
            let first = block * 256 + (block >= 10 ? gap : 0)
            device.deliver([Array(repeating: 0.1, count: 256)], hostTime: hostTime(frame: first, rate: rate))
        }
        device.stop()
        return capture.summary()
    }

    @Test("A gap of 50 ms or just under isn't a dropout, as in ShowRecorder's Capture", arguments: fiftyMilliseconds)
    func gapUnderThreshold(rate: Double, fiftyMilliseconds: Int) throws {
        for gap in [fiftyMilliseconds - 1, fiftyMilliseconds] {
            let summary = try Self.summary(afterGap: gap, rate: rate)
            #expect(summary.dropouts == 0 && summary.droppedFrames == 0, "gap of \(gap) frames")
            #expect(summary.blocks == 20)
        }
    }

    @Test("A gap just over 50 ms is a dropout, with its frames", arguments: fiftyMilliseconds)
    func gapOverThreshold(rate: Double, fiftyMilliseconds: Int) throws {
        let summary = try Self.summary(afterGap: fiftyMilliseconds + 1, rate: rate)
        #expect(summary.dropouts == 1)
        #expect(summary.droppedFrames == fiftyMilliseconds + 1)
    }

    @Test("A little jitter in the host times isn't a dropout")
    func jitter() throws {
        let rate = 48_000.0
        let device = FakeAudioDevice(inputChannelCount: 1, sampleRate: rate)
        let capture = try Self.capture(device, rate: rate, channels: 1)
        for block in 0..<100 {
            let jitter: Int64 = block % 2 == 0 ? 2_000 : -2_000  // About 4 frames either way.
            let time = Int64(Self.hostTime(frame: block * 256, rate: rate)) + jitter
            device.deliver([Array(repeating: 0.1, count: 256)], hostTime: UInt64(time))
        }
        device.stop()
        #expect(capture.summary().dropouts == 0)
    }

    @Test("Blocks without a host time, or with time going backward, are never dropouts")
    func noTime() throws {
        let device = FakeAudioDevice(inputChannelCount: 1)
        let capture = try Self.capture(device, rate: 48_000, channels: 1)
        for _ in 0..<5 { device.deliver([Array(repeating: 0.1, count: 64)], hostTime: 0) }
        device.deliver([Array(repeating: 0.1, count: 64)], hostTime: 5_000_000)
        device.deliver([Array(repeating: 0.1, count: 64)], hostTime: 1_000)
        device.stop()
        let summary = capture.summary()
        #expect(summary.dropouts == 0 && summary.blocks == 7)
    }

    @Test("A block with another channel count is counted; the channels both have are still measured")
    func channelCountMismatch() throws {
        let device = FakeAudioDevice(inputChannelCount: 3)
        let capture = try Self.capture(device, rate: 48_000, channels: 2)
        device.deliver([[0.5, 0.5], [0.25, 0.25], [1, 1]])
        device.deliver([[0.5, 0.5]])
        device.deliver([[0.5, 0.5], [0.25, 0.25]])
        device.stop()
        let summary = capture.summary()
        #expect(summary.channelCountMismatches == 2)
        #expect(summary.channels.count == 2)
        #expect(summary.channels[0].clippedSamples == 0 && summary.channels[1].hasSignal)
        #expect(summary.frames == 6)
    }

    @Test("Nothing delivered: an empty summary that still encodes")
    func nothing() throws {
        let capture = SignalCapture(channelCount: 2, sampleRate: 48_000, hostTicksPerSecond: Self.ticks)
        let summary = capture.summary()
        #expect(summary.frames == 0 && summary.blocks == 0)
        #expect(summary.channels.allSatisfy { $0.peakDBFS == nil && $0.rmsDBFS == nil && !$0.hasSignal })
        _ = try JSONEncoder().encode(summary)
    }

    @Test("Host ticks per second from the Mach timebase: 24 MHz on Apple silicon, nanoseconds on Intel")
    func hostTicks() {
        #expect(SignalCapture.hostTicksPerSecond(timebaseNumerator: 125, denominator: 3) == 24_000_000)
        #expect(SignalCapture.hostTicksPerSecond(timebaseNumerator: 1, denominator: 1) == 1_000_000_000)
        #expect(SignalCapture.hostTicksPerSecond(timebaseNumerator: 0, denominator: 1) == nil)
        #expect(SignalCapture.hostTicksPerSecond(timebaseNumerator: 1, denominator: 0) == nil)
    }
}
