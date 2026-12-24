#if canImport(Network)
import OSC

/// A driver that reads and writes what each USB Channel it sends carries (ShowRecorder #1400): the X Air's 18 USB
/// sends, and the X32's and M32's 32 card outputs by blocks of 8. Not the WING.
public protocol USBRoutingControl: Sendable {
    /// Every USB Channel's route, as the Mixer has it now, and the connection it was read on, which a write needs. Throws
    /// when the Mixer doesn't answer all of it, rather than giving half a routing.
    func readUSBRouting() async throws(MixerLinkProblem) -> (routing: USBSendRouting, connection: MixerConnection)
    /// Writes exactly what `routing` holds, then reads the Mixer again and returns what of it doesn't read back as
    /// written: empty when all of it does. That result is the only sign a write landed (OSC over UDP is never
    /// acknowledged), so handle it. Writing a whole routing read earlier puts it back, which is Undo. A routing of
    /// another family is refused before anything is written. Nil: `connection`, from the read, is no longer the
    /// connection to that Mixer, and nothing was written (#89).
    func setUSBRouting(_ routing: USBSendRouting, on connection: MixerConnection) async throws(MixerLinkProblem) -> USBSendRouting?
}

extension USBSendRouting {
    /// The standard routing for a multitrack on `family` (Eric, 2026-12-19), or nil where there is none: the X32 with
    /// the main mix on 31-32 (no confirmed way to write it, see `X32CardRouting`), and the WING.
    public static func standard(for family: MixerFamily, lastTwo: LastTwoUSBChannels) -> USBSendRouting? {
        switch (family, lastTwo) {
        case (.xAir, _): .xAir(.standard(lastTwo: lastTwo))
        case (.x32, .inputs): .x32(.standard())
        default: nil
        }
    }
}

/// The X Air reads each send at `/routing/usb/NN` = [source, tap] (probed on Eric's XR18, firmware 1.26, ShowRecorder
/// #20) and writes it as two values, `/routing/usb/NN/src` and `/routing/usb/NN/pos`, as Patrick-Gilles Maillot's
/// `XAirSetSceneParse.c` sets them. That parser is the only source for the write form: it is not yet confirmed on a
/// real desk. ShowRecorder's `tools/mixer-sim` accepts those sets, so a write reads back confirmed against the sim.
/// The read-back says whether they landed. A real XR18 (firmware 1.26) sends nothing back for a set to a sender that
/// hasn't subscribed. Once the sender has sent /xremote, the set is pushed back about 3 ms later as a normal message
/// with its value at the leaf address (`/routing/usb/NN/pos ,i 8`), which never answers a read of `/routing/usb/NN`:
/// replies are matched by exact address. No message without arguments was seen either way.
extension XAirDriver: USBRoutingControl {
    public func readUSBRouting() async throws(MixerLinkProblem) -> (routing: USBSendRouting, connection: MixerConnection) {
        let connection = try await queries.connection()   // first, so a swap during the read leaves it out of date
        return (try await usbRouting(), connection)
    }

    func usbRouting() async throws(MixerLinkProblem) -> USBSendRouting {
        var routing = XAirUSBRouting()
        for usb in 1...XAirUSBRouting.usbChannelCount {
            let values = try await queries.ints(at: Self.usbSendAddress(usb), count: 2)
            routing.sends[usb] = XAirUSBRouting.Send(source: Int(values[0]), tap: Int(values[1]))
        }
        return .xAir(routing)
    }

    public func setUSBRouting(_ routing: USBSendRouting, on connection: MixerConnection) async throws(MixerLinkProblem) -> USBSendRouting? {
        guard case .xAir(let wanted) = routing else { throw .other("An X32 routing can't be written to an X Air") }
        var messages: [OSCMessage] = []
        for (usb, send) in wanted.sends.sorted(by: { $0.key < $1.key }) where (1...XAirUSBRouting.usbChannelCount).contains(usb) {
            messages.append(OSCMessage(Self.usbSendAddress(usb) + "/src", [.int(Int32(send.source))]))
            messages.append(OSCMessage(Self.usbSendAddress(usb) + "/pos", [.int(Int32(send.tap))]))
        }
        guard try await queries.send(messages, on: connection) else { return nil }
        return routing.unconfirmed(in: try await usbRouting())
    }

    static func usbSendAddress(_ usb: Int) -> String { String(format: "/routing/usb/%02d", usb) }
}

/// The X32 reads and writes its card outputs at `/config/routing/CARD/1-8` … `25-32` (Maillot's `X32CfgMain.h`;
/// Bitfocus Companion's X32 module sets them there), the user outs a block on user outs carries at
/// `/config/userrout/out/01…48`, and the user ins a block on user ins carries at `/config/userrout/in/01…32` (both
/// again). Checked against the fake X32 only: not on a real desk (ShowRecorder #199).
extension X32Driver: USBRoutingControl {
    public func readUSBRouting() async throws(MixerLinkProblem) -> (routing: USBSendRouting, connection: MixerConnection) {
        let connection = try await queries.connection()   // first, so a swap during the read leaves it out of date
        return (try await usbRouting(), connection)
    }

    func usbRouting() async throws(MixerLinkProblem) -> USBSendRouting {
        var routing = X32CardRouting()
        for (block, name) in X32InputBlocks.blockNames.enumerated() {
            routing.cardBlocks[block] = Int(try await queries.int(at: "/config/routing/CARD/" + name))
        }
        for block in routing.cardBlocks.keys.sorted() {
            let bank = routing.cardBlocks[block]!
            for out in X32CardRouting.userOuts(ofBank: bank).map(Array.init) ?? [] {
                routing.userOuts[out] = Int(try await queries.int(at: Self.userOutAddress(out)))
            }
            for input in X32CardRouting.userIns(ofBank: bank).map(Array.init) ?? [] {
                routing.userIns[input] = Int(try await queries.int(at: Self.userInAddress(input)))
            }
        }
        return .x32(routing)
    }

    public func setUSBRouting(_ routing: USBSendRouting, on connection: MixerConnection) async throws(MixerLinkProblem) -> USBSendRouting? {
        guard case .x32(let wanted) = routing else { throw .other("An X Air routing can't be written to an X32") }
        var messages: [OSCMessage] = []
        // User outs and ins first, so a block moved onto them carries the right sources from the start.
        for (out, source) in wanted.userOuts.sorted(by: { $0.key < $1.key }) where (1...48).contains(out) {
            messages.append(OSCMessage(Self.userOutAddress(out), [.int(Int32(source))]))
        }
        for (input, source) in wanted.userIns.sorted(by: { $0.key < $1.key }) where (1...32).contains(input) {
            messages.append(OSCMessage(Self.userInAddress(input), [.int(Int32(source))]))
        }
        for (block, bank) in wanted.cardBlocks.sorted(by: { $0.key < $1.key }) where X32InputBlocks.blockNames.indices.contains(block) {
            messages.append(OSCMessage("/config/routing/CARD/" + X32InputBlocks.blockNames[block], [.int(Int32(bank))]))
        }
        guard try await queries.send(messages, on: connection) else { return nil }
        guard case .x32(var readBack) = try await usbRouting() else { return routing }
        // A user out or in written for a block that doesn't carry them now isn't read by `usbRouting()`: read it too.
        for out in wanted.userOuts.keys.sorted() where readBack.userOuts[out] == nil && (1...48).contains(out) {
            readBack.userOuts[out] = Int(try await queries.int(at: Self.userOutAddress(out)))
        }
        for input in wanted.userIns.keys.sorted() where readBack.userIns[input] == nil && (1...32).contains(input) {
            readBack.userIns[input] = Int(try await queries.int(at: Self.userInAddress(input)))
        }
        return routing.unconfirmed(in: .x32(readBack))
    }

    static func userOutAddress(_ out: Int) -> String { String(format: "/config/userrout/out/%02d", out) }
    static func userInAddress(_ input: Int) -> String { String(format: "/config/userrout/in/%02d", input) }
}

/// Reading and writing the found Mixer's USB routing, so an app needn't know the family before it asks. A Mixer whose
/// driver can't (the WING) throws.
extension DetectingMixerDriver: USBRoutingControl {
    public func readUSBRouting() async throws(MixerLinkProblem) -> (routing: USBSendRouting, connection: MixerConnection) {
        try await routingControl().readUSBRouting()
    }

    public func setUSBRouting(_ routing: USBSendRouting, on connection: MixerConnection) async throws(MixerLinkProblem) -> USBSendRouting? {
        try await routingControl().setUSBRouting(routing, on: connection)
    }

    private func routingControl() async throws(MixerLinkProblem) -> any USBRoutingControl {
        guard let control = try await foundDriver() as? any USBRoutingControl else {
            throw .other("This Mixer's USB routing can't be read or set from here")
        }
        return control
    }
}
#endif
