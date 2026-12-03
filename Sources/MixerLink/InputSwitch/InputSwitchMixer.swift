/// What went wrong on the way to a Mixer while switching its inputs (#27), with no wording: each app says it in its
/// own words (#41). The address is the one the caller asked.
public enum InputSwitchProblem: Error, Equatable, Sendable {
    /// Nothing answered at the address: a wrong address, the Mixer off, or it stopped answering partway.
    case noReply
    /// This device isn't on a network that can reach the Mixer.
    case networkUnreachable
    /// Local network access is turned off for the app.
    case localNetworkDenied
    /// The address isn't a valid host.
    case invalidAddress
    /// No Mixer by that name was found on the network.
    case hostNotFound
    /// A connection couldn't be opened, for a reason with no case of its own: the code is kept for support.
    case cantConnect(port: UInt16, code: Int)
    /// A Mixer answered, but its inputs can't be switched to USB from here (a WING).
    case notSwitchable
    case other(String)
}

/// The seam under the Input Switch module (#27): a Mixer at one address, as much of it as switching its inputs needs.
/// Two adapters meet it: the Mixer Link drivers, for a real Mixer on the network, and `InMemoryMixer`, for tests.
public protocol InputSwitchMixer: Sendable {
    /// Finds which family answers, and says what its inputs can do.
    func capabilities() async throws(InputSwitchProblem) -> InputSwitchCapabilities
    /// Reads what every input takes: on an X32 or M32, with the blocks they come from.
    func usbReturns() async throws(InputSwitchProblem) -> USBReturnRouting
    /// Writes exactly the inputs `routing` lists; on an X32 or M32, exactly its blocks. Nothing says whether it arrived.
    func setUSBReturns(_ routing: USBReturnRouting) async
    /// Reads every input's USB trim. Throws on a Mixer whose `capabilities()` say it has none.
    func usbTrims() async throws(InputSwitchProblem) -> USBReturnTrims
    /// Writes exactly the trims `trims` lists.
    func setUSBTrims(_ trims: USBReturnTrims) async
}
