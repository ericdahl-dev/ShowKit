#if canImport(Network)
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
        // A routing with X32 blocks was read from another desk: its channels are that desk's inputs, not these.
        guard routing.inputBlocks == nil else { return }
        for (channel, on) in routing.channels.sorted(by: { $0.key < $1.key }) where (1...Self.channelCount).contains(channel) {
            await client.send(OSCMessage(String(format: "/ch/%02d/preamp/rtnsw", channel), [.int(on ? 1 : 0)]))
        }
        if let on = routing.auxReturn {
            await client.send(OSCMessage(Self.auxReturnSwitch, [.int(on ? 1 : 0)]))
        }
    }

    static let auxReturnSwitch = "/rtn/aux/preamp/rtnsw"
}

/// The X-Air's USB return trims (SoundcheckPlayer #76): `/ch/NN/preamp/rtntrim` and `/rtn/aux/preamp/rtntrim`, a float
/// 0…1 for -18…+18 dB in 0.25 dB steps (Patrick-Gilles Maillot's `XAirSetSceneParse.c`, `Xp_linf(-18., 36., 0.25)`).
/// Only the USB signal's level: the preamp (AD) gain is `/headamp/NN/gain`, never written here.
extension XAirDriver: USBTrimControl {
    public func usbTrims() async throws(MixerLinkProblem) -> USBReturnTrims {
        var trims = USBReturnTrims()
        for channel in 1...Self.channelCount {
            trims.channels[channel] = Self.usbTrim.db(ofOSC: try await queries.float(at: Self.trimAddress(channel)))
        }
        // An aux return that doesn't answer stays unread (nil), so it is never set or restored.
        if let value = try? await queries.float(at: Self.auxReturnTrim) { trims.auxReturn = Self.usbTrim.db(ofOSC: value) }
        return trims
    }

    public func setUSBTrims(_ trims: USBReturnTrims) async {
        for (channel, db) in trims.channels.sorted(by: { $0.key < $1.key }) where (1...Self.channelCount).contains(channel) {
            await client.send(OSCMessage(Self.trimAddress(channel), [.float(Self.usbTrim.oscFloat(db))]))
        }
        if let db = trims.auxReturn {
            await client.send(OSCMessage(Self.auxReturnTrim, [.float(Self.usbTrim.oscFloat(db))]))
        }
    }

    static func trimAddress(_ channel: Int) -> String { String(format: "/ch/%02d/preamp/rtntrim", channel) }
    static let auxReturnTrim = "/rtn/aux/preamp/rtntrim"
    /// -18 to +18 dB in 0.25 dB steps.
    static let usbTrim = X32Values(steps: 144, toDb: { -18 + $0 * 36 }, toFloat: { (max(-18, min(18, $0)) + 18) / 36 })
}
#endif
