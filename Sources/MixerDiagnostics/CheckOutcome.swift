// What every check reports (#71), in one shape, so the runner and the report treat all checks alike. These go into
// the report's JSON as they are: a raw value never changes once released (that would move the report to a new
// schema version).

/// One of Mixer Check's checks, in the order the runner runs them.
public enum CheckID: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    /// This iPhone, iPad or Mac: its model, its OS and whether it has a USB-C port.
    case deviceFacts = "device.facts"
    /// The USB audio route: which interface, how many channels, at what rate.
    case usbDevice = "usb.device"
    /// Which sample rates the interface takes.
    case usbRates = "usb.rates"
    /// A few seconds of input: levels, clipping and dropouts per USB Channel.
    case usbCapture = "usb.capture"
    /// A quiet tone on each USB return, one at a time, that the person says they heard or not. Opt-in.
    case usbSweep = "usb.sweep"
    /// Finding the Mixer on the network.
    case networkDiscovery = "network.discovery"
    /// Reading the Mixer's Sources over the Mixer Link.
    case linkRead = "link.read"
    /// Renaming one channel and putting the name back. Opt-in.
    case linkRename = "link.rename"
}

/// How a check came out.
public enum CheckStatus: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case passed
    case failed
    /// Not run: nothing to check (no USB route, no Mixer), or not chosen.
    case skipped
    /// Ran, and works, but something is worth a look.
    case warning
}

/// One check's result: its status, and why, as a stable reason code the app words (ShowKit #41). Never a sentence.
public struct CheckOutcome: Sendable, Equatable, Codable {
    public var id: CheckID
    public var status: CheckStatus
    /// A stable code such as "noRoute" or "rateNotRestored"; nil when the status says it all.
    public var reason: String?
    public var durationMilliseconds: Int?

    public init(id: CheckID, status: CheckStatus, reason: String? = nil, durationMilliseconds: Int? = nil) {
        self.id = id
        self.status = status
        self.reason = reason
        self.durationMilliseconds = durationMilliseconds
    }
}
