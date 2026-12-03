import Foundation

/// The trim on each Mixer input's USB return, in dB (SoundcheckPlayer #76): on an X-Air, input channels 1-16
/// (`/ch/NN/preamp/rtntrim`) and the aux return (`/rtn/aux/preamp/rtntrim`). It sets the level of the USB signal only;
/// the preamp's own (AD) gain is a separate setting this never touches. Codable, so the app can keep what it changed and
/// restore it, like `USBReturnRouting`.
public struct USBReturnTrims: Equatable, Sendable, Codable {
    /// Input channel (from 1) to its USB trim in dB. Only the channels read, or to be written.
    public var channels: [Int: Double]
    /// The aux return's USB trim in dB; nil when not read, or not to be written.
    public var auxReturn: Double?

    public init(channels: [Int: Double] = [:], auxReturn: Double? = nil) {
        self.channels = channels
        self.auxReturn = auxReturn
    }

    public var isEmpty: Bool { channels.isEmpty && auxReturn == nil }
}

#if canImport(Network)
/// A driver that can read and set the USB return trims (SoundcheckPlayer #76). The X-Air first.
public protocol USBTrimControl: Sendable {
    /// Reads every input's USB trim: channels 1-16 and, where the Mixer has one, the aux return.
    func usbTrims() async throws(MixerLinkProblem) -> USBReturnTrims
    /// Writes exactly the trims `trims` lists, nothing else.
    func setUSBTrims(_ trims: USBReturnTrims) async
}
#endif
