#if os(iOS)
import AVFAudio
import MixerDiagnostics

/// The USB description on iOS (#71), from the shared audio session's current route.
///
/// It reads the session as it is: it doesn't set the category, activate the session or ask for the microphone, so it
/// shows no prompt. Run it after the route check (`SessionRouteProbe.route()`), which does all three. From the route's
/// first input port (or first output, when there is no input) it takes the name and the port type; for each direction
/// the channel counts, the most channels, the latency, each channel's name, number and label, and the port's data
/// sources; and the rate and the I/O buffer. iOS gives no manufacturer, rate list or clock, so those stay nil.
public struct SessionDescriber: USBDescriber {
    public init() {}

    @concurrent public func describe() async -> USBDescription? {
        let session = AVAudioSession.sharedInstance()
        let route = session.currentRoute
        guard let port = route.inputs.first ?? route.outputs.first else { return nil }
        let input = route.inputs.isEmpty ? nil : USBSide(
            channelCount: session.inputNumberOfChannels, maximumChannelCount: session.maximumInputNumberOfChannels,
            latencySeconds: session.inputLatency, channels: Self.channels(of: route.inputs),
            dataSources: route.inputs.first?.dataSources?.map(\.dataSourceName),
            selectedDataSource: route.inputs.first?.selectedDataSource?.dataSourceName)
        let output = route.outputs.isEmpty ? nil : USBSide(
            channelCount: session.outputNumberOfChannels, maximumChannelCount: session.maximumOutputNumberOfChannels,
            latencySeconds: session.outputLatency, channels: Self.channels(of: route.outputs),
            dataSources: route.outputs.first?.dataSources?.map(\.dataSourceName),
            selectedDataSource: route.outputs.first?.selectedDataSource?.dataSourceName)
        return USBDescription(
            name: port.portName, transport: port.portType.rawValue, nominalRate: session.sampleRate,
            ioBufferSeconds: session.ioBufferDuration, input: input, output: output)
    }

    /// The ports' channels, numbered as iOS numbers them, with their names and labels. A label of 0 (unused) or
    /// 0xFFFFFFFF (unknown) is nil.
    static func channels(of ports: [AVAudioSessionPortDescription]) -> [ChannelFacts] {
        ports.flatMap { $0.channels ?? [] }.map { channel in
            let label = channel.channelLabel
            return ChannelFacts(number: channel.channelNumber, name: channel.channelName,
                                label: label == 0 || label == 0xFFFF_FFFF ? nil : String(label))
        }
    }
}
#endif
