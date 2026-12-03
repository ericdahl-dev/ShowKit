#if canImport(Network)
import Foundation

/// Where a Mixer listens for OSC. Each family has its own port (`MixerFamily.probe`): X-Air mixers use UDP 10024, the
/// X32 and M32 10023.
public struct MixerEndpoint: Equatable, Sendable {
    public var host: String
    public var port: UInt16

    /// The port an address typed without one is asked on first: the first family's. Detection asks the others too.
    public static var defaultPort: UInt16 { MixerFamily.allCases[0].probe.port }

    public init(host: String, port: UInt16 = MixerEndpoint.defaultPort) {
        self.host = host
        self.port = port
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

/// Why the Mixer Link is down, in terms an operator can act on.
public enum MixerLinkProblem: Error, Equatable, Sendable {
    /// Nothing answered at that address: wrong IP, or the Mixer is off.
    case noReply(host: String)
    /// The device isn't on a network that can reach the Mixer.
    case networkUnreachable
    /// iOS local network access is turned off for ShowRecorder.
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
    case other(String)

    public var message: String {
        switch self {
        case .noReply(let host):
            "No Mixer answered at \(host). Check the IP address, and that you're on the same network as the Mixer."
        case .networkUnreachable:
            "You're not on a network that can reach the Mixer. Join the Mixer's Wi-Fi network."
        case .localNetworkDenied:
            "ShowRecorder isn't allowed to use the local network. Turn on Local Network for ShowRecorder in Settings › Privacy & Security."
        case .invalidAddress(let text):
            "\"\(text)\" isn't a valid Mixer address. Enter its IP address, such as 192.168.1.20, or its name, such as xr18.local."
        case .hostNotFound(let host):
            "No Mixer named \(host) was found on this network. Check the name, or enter the Mixer's IP address."
        case .gainMoveInterrupted(let step):
            "The Mixer stopped answering partway through moving channel \(step.channel)'s gain. Undo puts back what was changed."
        case .gainMovedSinceStep:
            "The preamp's gain was changed after auto-gain moved it (by clip protection or on the Mixer), so it was left as it is. Undo puts the earlier gain back, and that undoes the change made since."
        case .noPreamp(let channel):
            "Channel \(channel) on the Mixer has no preamp (its input is digital), so its gain can't be set."
        case .fedFromUSB(let channel):
            "Channel \(channel) is fed from USB on the Mixer, so its preamp can't change what's recorded."
        case .cantConnect(let host, let port, let code):
            "ShowRecorder couldn't open a connection to the Mixer at \(host):\(port) (error \(code)). Check the address in Settings › Mixer Link and try Connect again."
        case .other(let description):
            "The mixer connection failed: \(description)"
        }
    }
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
}

extension MixerDriver {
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
    public var name: String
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
