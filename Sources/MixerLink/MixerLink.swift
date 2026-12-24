#if canImport(Network)
import Foundation

/// Where a Mixer listens for OSC. Each family has its own port (`MixerFamily.probe`): X-Air mixers use UDP 10024, the
/// X32 and M32 10023.
public struct MixerEndpoint: Equatable, Sendable {
    public var host: String
    public var port: UInt16
    /// The network interface the Mixer was found on ("en2"): the Link is held to that network while the system lists
    /// it (#92). Nil for an address typed or remembered: the Link then goes wherever the system routes the address, as
    /// it always has.
    public var interfaceName: String?
    /// Where each connection to this endpoint records the network it's actually held to (#92), for the Link to report.
    var binding: LinkBinding?

    /// The port an address typed without one is asked on first: the first family's. Detection asks the others too.
    public static var defaultPort: UInt16 { MixerFamily.allCases[0].probe.port }

    public init(host: String, port: UInt16 = MixerEndpoint.defaultPort, interfaceName: String? = nil) {
        self.host = host
        self.port = port
        self.interfaceName = interfaceName
    }

    /// The same host, port and network; where connections record their network doesn't count.
    public static func == (lhs: MixerEndpoint, rhs: MixerEndpoint) -> Bool {
        lhs.host == rhs.host && lhs.port == rhs.port && lhs.interfaceName == rhs.interfaceName
    }
}

/// What a Mixer says about itself.
public struct MixerIdentity: Equatable, Sendable {
    public var networkName: String
    public var model: String
    public var firmware: String

    public init(networkName: String, model: String, firmware: String) {
        self.networkName = networkName
        self.model = model
        self.firmware = firmware
    }

    /// "FOH (XR18)", or the model alone when the Mixer has no network name (#647).
    public var nameAndModel: String {
        let name = networkName.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? model : "\(name) (\(model))"
    }
}

/// One unbroken connection to the Mixer that answered as `identity` (#89). Another connection never equals it, even to a
/// Mixer with the same name, or to the same Mixer after a reconnect.
public struct MixerConnection: Equatable, Sendable {
    public let identity: MixerIdentity
    let session: UUID

    /// A connection no driver has, for an app's tests: every real Mixer refuses a write on it.
    public init(identity: MixerIdentity) {
        self.init(identity: identity, session: UUID())
    }

    init(identity: MixerIdentity, session: UUID) {
        self.identity = identity
        self.session = session
    }
}

/// What one Mixer model can do over USB, as its driver knows it.
public struct MixerCapabilities: Equatable, Sendable {
    /// USB Channels the Mixer sends to the recorder. Nil when the model sends no multichannel USB
    /// audio or the driver doesn't know the model.
    public var usbChannelCount: Int?
    /// How many USB Channels, from the first, the driver can give a Source name and color.
    public var nameableUSBChannelCount: Int

    public init(usbChannelCount: Int?, nameableUSBChannelCount: Int) {
        self.usbChannelCount = usbChannelCount
        self.nameableUSBChannelCount = nameableUSBChannelCount
    }
}

/// Why the Mixer Link is down, or why a gain move didn't happen: what happened, with the host, port, channel or step
/// it happened to. ShowKit has no words for it; each app words every case itself (#41), so none names another app.
public enum MixerLinkProblem: Error, Equatable, Sendable {
    /// Nothing answered at that address: wrong IP, or the Mixer is off.
    case noReply(host: String)
    /// The device isn't on a network that can reach the Mixer.
    case networkUnreachable
    /// The app isn't allowed to use the local network (iOS and macOS Local Network privacy).
    case localNetworkDenied
    /// The address typed in isn't a valid host.
    case invalidAddress(String)
    /// No Mixer by that name (such as "xr18.local") was found on the network.
    case hostNotFound(String)
    /// Gain can't be set: input channel `channel` has no preamp (its source is digital, such as a card or USB input).
    case noPreamp(channel: Int)
    /// Gain can't be set: input channel `channel`, on the preamp a move would change, takes its signal from USB (the X
    /// Air's `/ch/NN/preamp/rtnsw`), so that preamp isn't in what it records (#1147). Nothing was written.
    case fedFromUSB(channel: Int)
    /// The Mixer stopped answering partway through a gain move (#450). `step` is what was written before it stopped,
    /// with the exact values from before, so it can be logged and undone.
    case gainMoveInterrupted(GainStep)
    /// Undo was asked to leave a preamp that moved after the step alone (#670), and it had: something else (clip protection,
    /// the operator) set its gain since. Nothing was written.
    case gainMovedSinceStep
    /// A connection to the Mixer couldn't be opened, for a reason with no words of its own: the code is kept for support.
    case cantConnect(host: String, port: UInt16, code: Int)
    /// Anything else, described for a log or a support report.
    case other(String)
}

extension MixerLinkProblem {
    /// A problem that passes, so connecting tries again before the Link goes down: a busy port (EADDRINUSE), as a
    /// loaded device sometimes reports for a moment (#655).
    var isPassing: Bool {
        if case .cantConnect(_, _, let code) = self { code == Int(EADDRINUSE) } else { false }
    }
}

/// Talks to one kind of Mixer: `XAirDriver` and `X32Driver`, with `DetectingMixerDriver` choosing between them.
public protocol MixerDriver: Sendable {
    func identify() async throws(MixerLinkProblem) -> MixerIdentity
    /// What the identified model sends over USB and how many of its USB Channels this driver can name.
    func capabilities(for identity: MixerIdentity) -> MixerCapabilities
    /// One Source per USB Channel, in USB Channel order.
    func sources(usbChannelCount: Int) async throws(MixerLinkProblem) -> [Source]
    /// Asks the Mixer to keep pushing changes for a while longer (X-Air: /xremote lasts 10 seconds) and
    /// checks that it is still there. Throws when it doesn't answer.
    func renewLiveUpdates() async throws(MixerLinkProblem)
    /// The Source changes the Mixer pushes while live updates are renewed. Ends when the driver goes away.
    func sourceChanges() -> AsyncStream<SourceChange>
    /// The Mixer's preamp control, which Mix Hold and auto-gain use (#442); nil when this driver can't set gain.
    var gainControl: (any GainControl)? { get }
    /// Whose naming habits the Sources' names follow, for `Source.displayName` (ShowRecorder #1386).
    var channelNameFamily: ChannelNameFamily { get }
}

extension MixerDriver {
    public var channelNameFamily: ChannelNameFamily { .other }
    public var gainControl: (any GainControl)? { nil }
}

/// A driver that is its own preamp control offers itself, so a new family's driver can't forget to.
extension MixerDriver where Self: GainControl {
    public var gainControl: (any GainControl)? { self }
}

/// A name or color the Mixer changed on one USB Channel's Source. Nil fields did not change.
public struct SourceChange: Equatable, Sendable {
    public var usbChannel: Int
    public var name: String?
    public var color: MixerColor?
    /// Set when a re-patch changed what the USB Channel carries (#21): its new `Source.routedFrom`, which can be nil.
    public var routedFrom: String??

    public init(usbChannel: Int, name: String? = nil, color: MixerColor? = nil, routedFrom: String?? = nil) {
        self.usbChannel = usbChannel
        self.name = name
        self.color = color
        self.routedFrom = routedFrom
    }
}

/// What the Mixer routes to a USB Channel, as shown on its meter and in its Stem's name.
public struct Source: Equatable, Sendable {
    /// The name as the Mixer has it. Unchanged by the icon-suffix rule: write this to Take.json.
    public var name: String
    /// The name to show and to name a Stem file after (ShowRecorder #1386). The same as `name` except on an X Air whose
    /// names end in the icon number Mixing Station adds ("vibes_16" shows as "vibes"). Set along with the other
    /// Sources by `ChannelDisplayNames.apply(to:family:)`; a Source made here shows its `name`.
    public var displayName: String
    public var color: MixerColor
    /// False when the Mixer had no name for it and `name` is the USB Channel default ("USB 07").
    public var hasMixerName: Bool
    /// Mixer state at the time it was read. Nil when the Mixer didn't report it.
    public var isMuted: Bool?
    /// Fader position, 0...1.
    public var fader: Float?
    /// The Mixer's input source index for the channel.
    public var inputSource: Int?
    /// What the Mixer routes to the USB Channel ("ch:5", "aux"), so a re-patch tells apart from a rename (#21). Nil
    /// when it carries nothing nameable, or the routing isn't known.
    public var routedFrom: String?

    public init(name: String, color: MixerColor, hasMixerName: Bool = true, isMuted: Bool? = nil, fader: Float? = nil, inputSource: Int? = nil) {
        self.name = name
        self.displayName = name
        self.color = color
        self.hasMixerName = hasMixerName
        self.isMuted = isMuted
        self.fader = fader
        self.inputSource = inputSource
    }

    /// The default for USB Channel `number` (1-based) when the Mixer gives no name.
    public static func fallback(usbChannel number: Int, color: MixerColor = .off) -> Source {
        Source(name: String(format: "USB %02d", number), color: color, hasMixerName: false)
    }
}

/// A Mixer scribble-strip color. "Inverted" is the X-Air style with colored background.
public struct MixerColor: Equatable, Sendable {
    public enum Hue: Int, Sendable, CaseIterable {
        case off, red, green, yellow, blue, magenta, cyan, white

        public var name: String { String(describing: self) }
    }

    public var hue: Hue
    public var inverted: Bool

    public init(hue: Hue, inverted: Bool) {
        self.hue = hue
        self.inverted = inverted
    }

    public static let off = MixerColor(hue: .off, inverted: false)

    /// X-Air color index: 0–7 are the hues, 8–15 the same hues inverted.
    public init(xAirIndex index: Int32) {
        let clamped = Int(max(0, min(15, index)))
        self.init(hue: Hue(rawValue: clamped % 8) ?? .off, inverted: clamped >= 8)
    }
}
#endif
