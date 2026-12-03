#if canImport(Network)
import OSC

/// The X32's and M32's inputs on the card, for a virtual soundcheck (SoundcheckPlayer #104). Not written yet: the
/// tests come first.
extension X32Driver: USBReturnControl {
    public func usbReturns() async throws(MixerLinkProblem) -> USBReturnRouting {
        USBReturnRouting()
    }

    public func setUSBReturns(_ routing: USBReturnRouting) async {}
}
#endif
