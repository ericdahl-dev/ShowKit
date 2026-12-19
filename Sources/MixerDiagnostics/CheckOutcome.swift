// What every check reports (#71), in one shape, so the runner and the report treat all checks alike. These go into
// the report's JSON as they are: a raw value never changes once released (that would move the report to a new
// schema version).

/// One of Mixer Check's checks, in the order the runner runs them. Mixer Check is mainly a data collector for Mixers
/// the apps don't support yet, so most checks also bring raw data back for the report.
public enum CheckID: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    /// This iPhone, iPad or Mac: its model, its OS and whether it has a USB-C port.
    case deviceFacts = "device.facts"
    /// The USB audio route: which interface, how many channels, at what rate.
    case usbDevice = "usb.device"
    /// The USB interface's full description: its channel names, rates, buffer, latency and clock (`USBDescription`).
    case usbDescription = "usb.description"
    /// Which sample rates the interface takes.
    case usbRates = "usb.rates"
    /// A few seconds of input: levels, clipping and dropouts per USB Channel.
    case usbCapture = "usb.capture"
    /// A quiet tone on each USB return, one at a time, that the person says they heard or not. Opt-in.
    case usbSweep = "usb.sweep"
    /// Finding the Mixer on the network.
    case networkDiscovery = "network.discovery"
    /// The raw replies to each known protocol's documented hello and info requests. Read-only.
    case networkProbes = "network.probes"
    /// Reading the Mixer's Sources over the Mixer Link.
    case linkRead = "link.read"
    /// Every parameter the protocol exposes, read one request at a time. Not in 0.8.0 (`notAvailableYet`).
    case linkDump = "link.dump"
    /// The Mixer's own change feed, recorded while the person changes things in the maker's app. Opt-in, read-only.
    /// Not in 0.8.0 (`notAvailableYet`).
    case linkWatch = "link.watch"
    /// Renaming one channel and putting the name back. Opt-in. Reserved: deferred past 0.9.0, but its raw value stays.
    case linkRename = "link.rename"

    /// The checks this release has no code for yet. The runner reports each as skipped, with the reason
    /// `notAvailable` (`CheckOutcome.notAvailable`), so a report always lists every check.
    public static let notAvailableYet: [CheckID] = [.linkDump, .linkWatch]
}

/// Why a check was skipped, where the reason is the check's own rather than a route or link problem. The raw value is
/// the reason code in `CheckOutcome.reason`.
public enum SkipReason: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    /// This release of Mixer Check doesn't have the check yet (`CheckID.notAvailableYet`).
    case notAvailable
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

extension CheckOutcome {
    /// A check this release doesn't have yet: skipped, with the reason `notAvailable`.
    public static func notAvailable(_ id: CheckID) -> CheckOutcome {
        CheckOutcome(id: id, status: .skipped, reason: SkipReason.notAvailable.rawValue)
    }
}
