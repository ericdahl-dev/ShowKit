import OSC

/// The X-Air's USB switches (SoundcheckPlayer #8), at the addresses the XR18 spike used (SoundcheckPlayer #13):
/// `/ch/NN/preamp/rtnsw` and `/rtn/aux/preamp/rtnsw`, an int, 1 when the input takes USB (firmware 1.26).
extension XAirDriver: USBReturnControl {
    public func usbReturns() async throws(MixerLinkProblem) -> USBReturnRouting {
        var routing = USBReturnRouting()
        for channel in 1...Self.channelCount {
            routing.channels[channel] = try await isFedFromUSB(channel: channel)
        }
        // An aux return that doesn't answer stays unread (nil), so it is never switched or restored.
        routing.auxReturn = try? await queries.int(at: Self.auxReturnSwitch) != 0
        return routing
    }

    public func setUSBReturns(_ routing: USBReturnRouting) async {
        for (channel, on) in routing.channels.sorted(by: { $0.key < $1.key }) where (1...Self.channelCount).contains(channel) {
            await client.send(OSCMessage(String(format: "/ch/%02d/preamp/rtnsw", channel), [.int(on ? 1 : 0)]))
        }
        if let on = routing.auxReturn {
            await client.send(OSCMessage(Self.auxReturnSwitch, [.int(on ? 1 : 0)]))
        }
    }

    static let auxReturnSwitch = "/rtn/aux/preamp/rtnsw"
}

extension XAirDriver: USBTrimControl {
    public func usbTrims() async throws(MixerLinkProblem) -> USBReturnTrims {
        USBReturnTrims()  // TODO(#76): stub for the red run
    }

    public func setUSBTrims(_ trims: USBReturnTrims) async {}
}
