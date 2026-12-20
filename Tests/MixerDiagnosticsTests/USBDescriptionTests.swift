import Foundation
import Testing

@testable import MixerDiagnostics

/// The USB description model (#71): the full description of the USB interface for the report. Plain values, so the
/// Core Audio and audio session describers fill it and the report encodes it on any platform.
@Suite("USB description")
struct USBDescriptionTests {
    static let rates: [Double] = [44_100, 48_000, 88_200, 96_000]

    static func description(rate: Double) -> USBDescription {
        let format = StreamFormat(sampleRate: rate, sampleRateRange: RateRange(minimum: rate, maximum: rate), bitsPerChannel: 24,
                                  formatID: "lpcm", channelsPerFrame: 18)
        let input = USBSide(
            channelCount: 18, maximumChannelCount: 18, latencySeconds: 0.0012, latencyFrames: 56, safetyOffsetFrames: 24,
            streams: [StreamFacts(physicalFormat: format, availableFormats: [format], latencyFrames: 12)],
            channels: [ChannelFacts(number: 1, name: "Ch 1", label: nil), ChannelFacts(number: 2, name: nil, label: "Right")],
            dataSources: ["Line"])
        return USBDescription(
            name: "X18/XR18", manufacturer: "Behringer", modelUID: "X18/XR18:1397:213", transport: "USB", nominalRate: rate,
            availableRateRanges: [RateRange(minimum: 44_100, maximum: 44_100), RateRange(minimum: 48_000, maximum: 48_000)],
            ioBufferSeconds: 512 / rate, bufferFrames: 512, bufferFrameRange: RateRange(minimum: 14, maximum: 4_096),
            clock: ClockFacts(domain: 0, source: 1, sources: [ClockSourceFacts(id: 1, name: "Internal")]),
            input: input, output: USBSide(channelCount: 18, channels: []))
    }

    @Test("A full description round-trips through JSON at each rate", arguments: rates)
    func roundTrip(rate: Double) throws {
        let description = Self.description(rate: rate)
        let decoded = try JSONDecoder().decode(USBDescription.self, from: JSONEncoder().encode(description))
        #expect(decoded == description)
        #expect(decoded.nominalRate == rate)
        #expect(decoded.input?.streams?.first?.physicalFormat?.sampleRate == rate)
    }

    @Test("The iOS shape, with no manufacturer, rate list or clock, leaves those keys out", arguments: rates)
    func iOSShape(rate: Double) throws {
        let description = USBDescription(
            name: "USB Audio", transport: "USBAudio", nominalRate: rate, ioBufferSeconds: 0.005,
            input: USBSide(channelCount: 2, maximumChannelCount: 18, latencySeconds: 0.002,
                           channels: [ChannelFacts(number: 1, name: "USB Audio 1")]))
        let data = try JSONEncoder().encode(description)
        let json = String(decoding: data, as: UTF8.self)
        for key in ["manufacturer", "modelUID", "availableRateRanges", "clock", "bufferFrames", "output"] {
            #expect(!json.contains("\"\(key)\""), "\(key)")
        }
        #expect(try JSONDecoder().decode(USBDescription.self, from: data) == description)
    }

    @Test("Non-finite numbers are left out of the JSON, so encoding never throws", arguments: rates)
    func nonFinite(rate: Double) throws {
        var description = Self.description(rate: rate)
        description.nominalRate = .nan
        description.ioBufferSeconds = .infinity
        description.availableRateRanges?.append(RateRange(minimum: 1, maximum: .infinity))
        description.bufferFrameRange = RateRange(minimum: -.infinity, maximum: 4)
        description.input?.latencySeconds = -.infinity
        description.input?.streams?[0].physicalFormat?.sampleRate = .nan
        description.input?.streams?[0].physicalFormat?.sampleRateRange = RateRange(minimum: .nan, maximum: rate)
        let data = try JSONEncoder().encode(description)
        let decoded = try JSONDecoder().decode(USBDescription.self, from: data)
        #expect(decoded.nominalRate == 0)
        #expect(decoded.ioBufferSeconds == nil)
        #expect(decoded.availableRateRanges?.count == 2)
        #expect(decoded.bufferFrameRange == nil)
        #expect(decoded.input?.latencySeconds == nil)
        #expect(decoded.input?.streams?[0].physicalFormat?.sampleRate == nil)
        #expect(decoded.input?.streams?[0].physicalFormat?.sampleRateRange == nil)
    }

    @Test("A range is well formed only when both ends are finite and the minimum is at most the maximum")
    func ranges() {
        #expect(RateRange(minimum: 44_100, maximum: 96_000).isWellFormed)
        #expect(RateRange(minimum: 48_000, maximum: 48_000).isWellFormed)
        #expect(!RateRange(minimum: 96_000, maximum: 44_100).isWellFormed)
        #expect(!RateRange(minimum: .nan, maximum: 1).isWellFormed)
        #expect(RateRange.finite(minimum: 96_000, maximum: 44_100) == RateRange(minimum: 44_100, maximum: 96_000))
        #expect(RateRange.finite(minimum: 1, maximum: .infinity) == nil)
    }

    @Test("An empty channel or clock source name is nil, never an empty string, in the JSON too")
    func emptyNames() throws {
        #expect(ChannelFacts(number: 3, name: "", label: "").name == nil)
        #expect(ChannelFacts(number: 3, name: "", label: "").label == nil)
        var channel = ChannelFacts(number: 3, name: "Kick")
        channel.name = ""
        let json = String(decoding: try JSONEncoder().encode(channel), as: UTF8.self)
        #expect(!json.contains("name"))
        var source = ClockSourceFacts(id: 2, name: "")
        #expect(source.name == nil)
        source.name = ""
        #expect(!String(decoding: try JSONEncoder().encode(source), as: UTF8.self).contains("name"))
    }

    @Test("A four-character code reads as its characters, or as hex when they aren't printable")
    func fourCharacterCodes() {
        #expect(StreamFormat.fourCharacterCode(0x6C70_636D) == "lpcm")
        #expect(StreamFormat.fourCharacterCode(0x2E6D_7033) == ".mp3")
        #expect(StreamFormat.fourCharacterCode(0x0000_0001) == "0x00000001")
        #expect(StreamFormat.fourCharacterCode(0x6C70_63FF) == "0x6C7063FF")
    }

    @Test("The fake describer returns what it was given", arguments: rates)
    func fake(rate: Double) async {
        #expect(await FakeUSBDescriber(Self.description(rate: rate)).describe() == Self.description(rate: rate))
        #expect(await FakeUSBDescriber(nil).describe() == nil)
    }
}
