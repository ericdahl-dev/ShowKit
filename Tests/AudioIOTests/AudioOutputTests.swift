import Testing

@testable import AudioIO

/// The output side of the boundary (#531): what a handler writes reaches each output channel, and the rest is silence.
@Suite("Audio output")
struct AudioOutputTests {
    @Test("Each output channel gets what the handler wrote; channels it leaves alone are silent")
    func handlerFillsChannels() throws {
        let device = FakeAudioDevice(inputChannelCount: 0, outputChannelCount: 4)
        try device.start(output: { block in
            // Channel 0 (USB return 1) and channel 2 (return 3) only.
            for c in [0, 2] where c < block.channelCount {
                for f in 0..<block.frameCount { block.channels[c][f] = Float(c + 1) / 10 }
            }
        })
        #expect(device.isOutputRunning)

        let out = device.pull(frameCount: 3)
        #expect(out.count == 4)
        #expect(out[0] == [0.1, 0.1, 0.1])
        #expect(out[1] == [0, 0, 0])
        #expect(out[2] == [0.3, 0.3, 0.3])
        #expect(out[3] == [0, 0, 0])
    }

    @Test("Before start and after stop, every output plays silence")
    func silenceWhenStopped() throws {
        let device = FakeAudioDevice(inputChannelCount: 0, outputChannelCount: 2)
        #expect(device.pull(frameCount: 2) == [[0, 0], [0, 0]])
        try device.start(output: { block in block.channels[0][0] = 1 })
        #expect(device.pull(frameCount: 2)[0] == [1, 0])
        device.stopOutput()
        #expect(!device.isOutputRunning)
        #expect(device.pull(frameCount: 2) == [[0, 0], [0, 0]])
    }

    @Test("The handler sees the device's channel count and the block's frame count and host time")
    func blockShape() throws {
        let device = FakeAudioDevice(inputChannelCount: 2, outputChannelCount: 18)
        try device.start(output: { block in
            block.channels[17][0] = Float(block.channelCount)
            block.channels[17][1] = Float(block.frameCount)
            block.channels[17][2] = Float(block.hostTime)
        })
        #expect(Array(device.pull(frameCount: 4, hostTime: 7)[17].prefix(3)) == [18, 4, 7])
    }

    @Test("Input and output run independently on one device")
    func fullDuplex() throws {
        let device = FakeAudioDevice(inputChannelCount: 1, outputChannelCount: 1)
        try device.start(input: { _ in })
        try device.start(output: { block in block.channels[0][0] = 0.5 })
        device.stop()
        #expect(!device.isRunning && device.isOutputRunning)
        #expect(device.pull(frameCount: 1) == [[0.5]])
    }
}
