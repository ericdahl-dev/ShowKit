#if canImport(Network)
import AutoGain
import Foundation
import Observation
import Telemetry

/// The Mixer Link as the record screen and the Soundcheck read it (#556), from `MixerSession.state`.
public enum MixerLinkState: Equatable, Sendable {
    /// No Link: the Link is idle.
    case notLinked
    /// Connecting to the Mixer at `host`.
    case connecting(host: String)
    /// Down, with the problem the operator reads (the Soundcheck shows its message).
    case down(MixerLinkProblem)
    /// Up, on the Ready Mixer's family.
    case linked(MixerIdentity, path: MixerLinkPath)
    /// Up, on another Mixer family than the Ready one (#647).
    case otherMixer(MixerIdentity)
}

/// Whether the linked Mixer is taken as the one plugged in by USB (#1018). Nothing a Mixer answers over the network
/// (`/xinfo`: its address, network name, model and firmware) ties it to the USB audio, and the USB audio names only the
/// Mixer family ("X18/XR18", "X-USB"). So after each new Link the session asks the network which Mixers of that family
/// answer: with only the linked one, it is the USB one, as before; with more, the operator picks it in Find Mixers.
/// Only where the check is on (`USBMixerCheckAvailability`, Debug + TestFlight); elsewhere nothing is asked.
public enum USBMixerCheck: Equatable, Sendable {
    /// Asking the network, or not asked yet for this Link: nothing moves the Mixer's gain until it's known.
    case checking
    /// No other Mixer of the linked one's family answered, or there is no network to ask.
    case onlyOne
    /// Mixers of the linked one's family that answer on this network, the linked one included, by address.
    case several([FoundMixer])
}

/// The Mixer Link as the app uses it (#556): whether it is offered for the Ready input, and when it connects, decided
/// here instead of across the app. The Link itself is `MixerLinkController`.
@MainActor
@Observable
public final class MixerSession {
    @ObservationIgnored private let link: MixerLinkController
    @ObservationIgnored private let store: UserDefaults
    @ObservationIgnored private let search: Search
    @ObservationIgnored private let checksUSBMixer: () -> Bool

    /// How the session asks which Mixers answer: on one network, as before #92, or on every network in a plan.
    private enum Search {
        case oneNetwork(() -> ScanRange?, scan: @Sendable ([String]) async -> [FoundMixer])
        case everyNetwork(@Sendable () async -> ScanPlan, scan: @Sendable (ScanPlan) async -> [FoundMixer])
    }

    /// Searches one network only (the one `network` gives), as before #92; `init(link:store:plan:scan:checksUSBMixer:)`
    /// searches every network.
    ///
    /// - Parameters:
    ///   - store: where the Mixer's address is remembered.
    ///   - network: the device's network, to look for a Template's Mixer by name; nil when there's none to scan.
    ///   - scan: asks those addresses who they are (Find Mixers).
    ///   - checksUSBMixer: whether the linked Mixer is checked as the one plugged in by USB (#1018), read live: the app
    ///     passes `USBMixerCheckAvailability` (Debug + TestFlight), which lives in Recording, above this module. Off,
    ///     the Link is as it was before #1018: no scan, the gain control offered at once, and Find Mixers asks nothing.
    public convenience init(
        link: MixerLinkController = MixerLinkController(), store: UserDefaults = .standard,
        network: @escaping () -> ScanRange? = { ScanRange.firstSystemNetwork() },
        scan: @escaping @Sendable ([String]) async -> [FoundMixer] = { await MixerScanner.scan(hosts: $0) },
        checksUSBMixer: @escaping () -> Bool = { false }
    ) {
        self.init(link: link, store: store, search: .oneNetwork(network, scan: scan), checksUSBMixer: checksUSBMixer)
    }

    /// Searches every network the device is on (#92): the #1018 check and a Template's Mixer by name look on all of
    /// them, and a Mixer found on one is linked on that network.
    ///
    /// - Parameters:
    ///   - store: where the Mixer's address is remembered.
    ///   - plan: the networks to search, such as `ScanPlan.current()`; none when there's nothing to scan.
    ///   - scan: asks every network in the plan who answers, such as `MixerScanner.scan(_:)`.
    ///   - checksUSBMixer: whether the linked Mixer is checked as the one plugged in by USB (#1018), read live; as in
    ///     `init(link:store:network:scan:checksUSBMixer:)`.
    public convenience init(
        link: MixerLinkController = MixerLinkController(), store: UserDefaults = .standard,
        plan: @escaping @Sendable () async -> ScanPlan,
        scan: @escaping @Sendable (ScanPlan) async -> [FoundMixer],
        checksUSBMixer: @escaping () -> Bool = { false }
    ) {
        self.init(link: link, store: store, search: .everyNetwork(plan, scan: scan), checksUSBMixer: checksUSBMixer)
    }

    private init(link: MixerLinkController, store: UserDefaults, search: Search, checksUSBMixer: @escaping () -> Bool) {
        self.link = link
        self.store = store
        self.search = search
        self.checksUSBMixer = checksUSBMixer
        address = store.string(forKey: Self.addressKey) ?? ""
        link.onConnected = { [weak self] identity in
            // A new Link is checked again before anything moves its gain (#1018).
            self?.connections += 1
            self?.usbMixerCheck = .checking
            // Only the model and firmware, each through its allowlist (#97); never the network name, serial or address.
            self?.sendEvent(.mixerLinkConnected(
                mixerFamily: String(describing: MixerFamily.reading(model: identity.model)),
                mixerModel: TelemetryMixerModel(reported: identity.model), firmware: TelemetryFirmware(reported: identity.firmware)))
            self?.linkCameUp(model: identity.model)
            // Channel names from the Mixer, once the app can use them: a Link to the Ready family with a named Source.
            if let self, self.sources.contains(where: \.hasMixerName) { self.featureUsed(.channelNames) }
        }
        link.onConnectFailed = { [weak self] address, problem in
            // By host, as `link.host` gives it, so "10.0.0.20" and "10.0.0.20:10024" are one chain.
            self?.connectFailed(at: MixerEndpoint(parsing: address)?.host ?? address, .init(problem))
        }
    }

    /// Sends mixer_feature_used for `feature` the first time it's used in this session, and never again (#97): the
    /// app's one `MixerSession` lives as long as the app, so that is once per app session. The session sends the
    /// features that live here (`channelNames`, `sameFamilyCheck`); the app sends its own (`autoGain`, `autoGainUndo`,
    /// `routingCheck`, `sceneMarker`) here too, so every feature goes through the same gate.
    public func featureUsed(_ feature: MixerFeature) {
        guard featuresUsed.insert(feature).inserted else { return }
        sendEvent(.mixerFeatureUsed(feature: feature))
    }

    /// The features already sent this session.
    @ObservationIgnored private var featuresUsed: Set<MixerFeature> = []

    /// The address whose failed connect chain mixer_link_failed was already sent for (#97); nil once a Link comes up or
    /// the Ready USB device changes. A chain is every connect to one address, from the first until the Link comes up on
    /// that Ready family, a connect goes to another address, or another device is Ready: the controller's busy-port
    /// retries and keep-trying loop, `retry()` and Connect pressed again all belong to it, so only its first failure is
    /// sent. Never sent; kept only until the app quits.
    @ObservationIgnored private var failureSentFor: String?

    /// While a Template's Mixer is being followed (#33), its connects' failures are held instead of sent: the saved
    /// address failing means nothing if the name search then links the Mixer elsewhere. Each load holds only its own
    /// connects' failures, by its number, and sends the last one held once it ends without a Link to the Ready family; a
    /// Link coming up drops every one held. So two loads at once each send at most one, and one that ends first never
    /// sends the other's or stops it holding.
    @ObservationIgnored private var heldFailures: [Int: (host: String, reason: MixerLinkFailureReason)] = [:]
    /// The Template loads under way, by number.
    @ObservationIgnored private var loadsUnderWay: Set<Int> = []
    /// Counts Template loads, to number them.
    @ObservationIgnored private var loads = 0
    /// The load that made the Link's latest connect; nil when the operator or a Ready device did. Only the latest
    /// connect reports a failure (the controller drops an older one's once a newer connect owns the Link), so a failure
    /// is this load's.
    @ObservationIgnored private var connectingLoad: Int?

    /// Sends mixer_link_failed for `address` once per chain, or holds it for the Template load whose connect failed.
    private func connectFailed(at address: String, _ reason: MixerLinkFailureReason) {
        if let load = connectingLoad, loadsUnderWay.contains(load) {
            heldFailures[load] = (address, reason)
            return
        }
        guard failureSentFor != address else { return }
        failureSentFor = address
        sendEvent(.mixerLinkFailed(reason: reason))
    }

    /// A Link came up. On the Ready family, or with no Mixer family Ready, the chain succeeded and ends; on another
    /// family than the Ready one (#647) it failed as wrong_family, once per chain.
    private func linkCameUp(model: String) {
        if let family, MixerFamily.reading(model: model) != family, let host = link.host {
            connectFailed(at: host, .wrongFamily)
        } else {
            failureSentFor = nil
            heldFailures = [:]
        }
    }

    /// Told of mixer_link_connected once per connection, with the Mixer family, model and firmware (ADR 0007, #1026,
    /// #97). Main actor only; the app sends it on. Does nothing until the app sets it.
    @ObservationIgnored public var sendEvent: (TelemetryEvent) -> Void = { _ in }

    /// The Mixer family of the Ready input; nil when it isn't a Mixer ShowRecorder links to, or nothing is Ready.
    public private(set) var family: MixerFamily?

    /// Whether Mixer Link is offered: only while an X Air or X32 is the Ready input. Everything below is nil or empty
    /// while it isn't, though the Link itself may still be up.
    public var isOffered: Bool { family != nil }

    /// The Link's status, while Mixer Link is offered, whichever Mixer it's to: Settings shows where the Link is and
    /// lets the operator connect to the Ready Mixer instead (#589).
    public var status: MixerLinkStatus? { isOffered ? link.status : nil }

    /// Whether Mixer Link is offered and the linked Mixer is the Ready input's family (#589): an XR18's Link says
    /// nothing about a Ready X32.
    private var linkedMixerIsReady: Bool {
        isOffered && link.identity.map { MixerFamily.reading(model: $0.model) } == family
    }

    /// One Source per USB Channel while the Link is up, offered and to the Ready Mixer's family (#589).
    public var sources: [Source] { linkedMixerIsReady ? link.sources : [] }

    /// The linked Mixer's gain control, while Mixer Link is offered, the linked Mixer is the Ready family and it is
    /// taken as the one plugged in by USB, read fresh each time (#508). Never a stale Link's: with another input Ready,
    /// or another Mixer family (#589), nothing moves a Mixer's gain; nor with another Mixer of the family on the
    /// network until the operator picks the USB one (#1018).
    public var gainControl: (any GainControl)? { linkedMixerIsReady && linkedMixerIsUSBMixer ? link.gainControl : nil }

    /// Whether the linked Mixer is the one plugged in by USB, as far as the session can tell (#1018).
    public private(set) var usbMixerCheck: USBMixerCheck = .checking

    /// Why the linked Mixer isn't yet taken as the one plugged in by USB, while Mixer Link is offered and the linked
    /// Mixer is the Ready family (#1018): still asking the network, or several of its family answer and none is picked.
    /// Nil once it is taken as the USB one, and whenever `identity` is nil.
    public var usbMixerUnsure: USBMixerCheck? {
        linkedMixerIsReady && !linkedMixerIsUSBMixer ? usbMixerCheck : nil
    }

    /// The Mixer the operator picked in Find Mixers as the one plugged in by USB (#1018); kept until the app quits.
    @ObservationIgnored private var pickedUSBMixer: FoundMixer?

    /// Counts new Links, so a check still asking the network is dropped once a newer Link is up.
    @ObservationIgnored private var connections = 0

    /// The Mixer Find Mixers found, by address and network (#92), while `address` is still its address: a Link to it
    /// uses that network. Never remembered between launches (interface numbers change between plug-ins), and an
    /// address typed in Settings is a different one, so it links unbound as before.
    @ObservationIgnored private var foundOn: (host: String, interface: NetworkInterface)?

    /// The network a Link to `address` uses: the one it was found on, if Find Mixers or a Template's search found it.
    /// With its label, so the status names it (#104).
    private func interface(for address: String) -> NetworkInterface? {
        foundOn.flatMap { $0.host == address ? $0.interface : nil }
    }

    /// Remembers that `mixer` was found on its network, and makes its address the session's.
    private func use(_ mixer: FoundMixer) {
        foundOn = mixer.interface.map { (mixer.host, $0) }
        address = mixer.host
    }

    /// The linked Mixer is the one picked in Find Mixers, or the only one of its family on the network.
    private var linkedMixerIsUSBMixer: Bool {
        // The check off (the App Store build): the linked Mixer is the USB one, as before #1018.
        guard checksUSBMixer() else { return true }
        if let pickedUSBMixer, let identity = link.identity, link.host == pickedUSBMixer.host {
            let samePick = identity.networkName == pickedUSBMixer.identity.networkName
                && identity.model == pickedUSBMixer.identity.model
                && Self.linkVouches(for: pickedUSBMixer, linkedOn: link.interfaceName)
            // A pick made on a network decides alone (#92): when the Link can't vouch for it, "only one answered" mustn't
            // offer the gain, since another desk at this address may have missed the scan.
            if samePick || pickedUSBMixer.interface != nil { return samePick }
        }
        return usbMixerCheck == .onlyOne
    }

    /// A Mixer picked on a network is the linked one only when the Link is held to that same network (#92). A Link that
    /// reports none (an address typed, or a network the connection couldn't be held to) may be on another desk at the
    /// same address, so it can't vouch for the pick. A pick from the old one-network scan names no network.
    private static func linkVouches(for picked: FoundMixer, linkedOn linkedInterface: String?) -> Bool {
        guard let pickedInterface = picked.interface?.name else { return true }
        return pickedInterface == linkedInterface
    }

    /// Two networks are the same unless both are known and differ (#92): an unbound Link may be on either.
    private static func sameNetwork(_ one: String?, _ other: String?) -> Bool {
        guard let one, let other else { return true }
        return one == other
    }

    /// Asks every network the session searches who answers: the Mixers found, and the networks searched in the plan's
    /// order. Nil when there's no network to ask.
    private func findMixers() async -> (found: [FoundMixer], networks: [NetworkInterface])? {
        switch search {
        case .oneNetwork(let network, let scan):
            guard let range = network() else { return nil }
            return (await scan(range.hosts), [])
        case .everyNetwork(let plan, let scan):
            let plan = await plan()
            guard !plan.networks.isEmpty else { return nil }
            return (await scan(plan), plan.networks.map(\.interface))
        }
    }

    /// Asks the network which Mixers of the linked one's family answer, after the Link came up (#1018). Read only:
    /// each address is asked `/xinfo`, as Find Mixers does.
    private func checkUSBMixer() async {
        guard let identity = link.identity, let host = link.host else { return }
        // The check off: no scan. Taken as the only one, so a check switched on later (StoreKit answering after the
        // Link came up, in TestFlight) doesn't leave the Link waiting on a scan that never ran.
        guard checksUSBMixer() else {
            usbMixerCheck = .onlyOne
            return
        }
        let connection = connections
        let family = MixerFamily.reading(model: identity.model)
        let linkedInterface = link.interfaceName
        // With no network to ask, nothing else can answer: the linked Mixer is taken as the only one, as before.
        let searched = await findMixers()
        // The check asked the network (#97): with no network to ask, it didn't.
        if searched != nil { featureUsed(.sameFamilyCheck) }
        // A newer Link has its own check.
        guard connection == connections else { return }
        let networks = searched?.networks ?? []
        var sameFamily = (searched?.found ?? []).filter { MixerFamily.reading(model: $0.identity.model) == family }
        // Every network counts (#92). A Link made on one network is that network's row; the same address on another
        // network is another Mixer, as far as anything can tell until #89. An unbound Link is any row at its address.
        if !sameFamily.contains(where: { $0.host == host && Self.sameNetwork($0.interface?.name, linkedInterface) }) {
            // The linked Mixer counts even when its reply to the scan was lost.
            sameFamily.append(FoundMixer(host: host, identity: identity, interface: networks.first { $0.name == linkedInterface }))
        }
        // By address, then in the plan's order (wired first).
        func order(_ mixer: FoundMixer) -> (UInt32, Int) {
            (ScanRange.parse(mixer.host) ?? 0, networks.firstIndex { $0.name == mixer.interface?.name } ?? networks.count)
        }
        sameFamily.sort { order($0) < order($1) }
        usbMixerCheck = sameFamily.count > 1 ? .several(sameFamily) : .onlyOne
    }

    /// Connects to `address`, on the network it was found on if it was (#92), and checks the new Link (#1018).
    private func linkAndCheck(to address: String) async {
        connectingLoad = nil
        await link.connect(to: address, on: interface(for: address), usbChannelCount: usbChannelCount)
        await checkUSBMixer()
    }

    /// The linked Mixer's identity, while Mixer Link is offered and the linked Mixer is the Ready family (#556, #589).
    public var identity: MixerIdentity? { linkedMixerIsReady ? link.identity : nil }

    /// The linked Mixer's identity when Mixer Link is offered but the Link is to another Mixer family than the Ready
    /// input's (#647), so the Soundcheck, auto-gain and the status chip say the Link is on another Mixer; nil otherwise.
    public var otherMixerLinked: MixerIdentity? { isOffered && !linkedMixerIsReady ? link.identity : nil }

    /// The Mixer Link as the record screen's chip and the Soundcheck read it, while Mixer Link is offered (#556): the
    /// Link's status, or the other Mixer it's on when that isn't the Ready Mixer's family (#647). Nil while not offered.
    public var state: MixerLinkState? {
        guard isOffered else { return nil }
        if let otherMixerLinked { return .otherMixer(otherMixerLinked) }
        switch link.status {
        case .idle: return .notLinked
        case .connecting(let host): return .connecting(host: host)
        case .down(let problem): return .down(problem)
        case .up(let identity, let path): return .linked(identity, path: path)
        }
    }

    /// The linked Mixer's network name, kept for saving a Template even while Mixer Link isn't offered (nothing Ready,
    /// another input), so a Template keeps finding its Mixer by name (#33, #556). Read only: nothing is sent to the Mixer.
    public var networkNameForTemplates: String? { link.identity?.networkName }

    /// What the linked Mixer sends over USB, while Mixer Link is offered and the linked Mixer is the Ready family
    /// (#556, #589).
    public var capabilities: MixerCapabilities? { linkedMixerIsReady ? link.capabilities : nil }

    /// The Ready input changed: its name as the system gives it, and how many USB Channels it sends. Callers pass nil
    /// when nothing is Ready, or the Ready input has no Mixer family (the App's rule: `recorder.isReady &&
    /// readyFamily != nil`, #556).
    public func ready(interfaceName: String?, usbChannelCount: Int) async {
        await ready(family: interfaceName.flatMap { MixerFamily(audioInterfaceName: $0) }, usbChannelCount: usbChannelCount)
    }

    /// The Ready input changed, with its Mixer family already decided by the App: in Debug builds the Demo signal
    /// counts as an X Air or an X32 (`DemoMixerLinkAvailability`, #417), so the Mixer Link test bench can be tried with
    /// no mixer plugged in. Nil when nothing is Ready or the input has no Mixer family.
    public func ready(family: MixerFamily?, usbChannelCount: Int) async {
        // Another Ready device starts a new failed-connect chain (#97), even at the same address.
        if family != self.family { failureSentFor = nil }
        self.family = family
        let countChanged = usbChannelCount != self.usbChannelCount
        self.usbChannelCount = usbChannelCount
        // A new USB Channel count re-reads the Sources, as the App always has (#556): over the Link that's up, or once
        // a connecting Link is up. An idle Link ignores it.
        if countChanged {
            await link.refreshSources(usbChannelCount: usbChannelCount)
        }
        // A remembered Mixer links when an X Air or X32 is Ready (#365), at launch or later; never over a Link that's
        // already up, connecting or down.
        if isOffered, !address.isEmpty, link.status == .idle {
            await linkAndCheck(to: address)
        }
    }

    /// Connects to the Mixer at `address`, whatever the Link is doing: the operator asked (Settings, Find Mixers).
    /// An empty address still tries, and the Link says it's invalid, as Settings always has (#556).
    public func connect() async {
        await linkAndCheck(to: address)
    }

    /// Connects to `mixer`, picked in Find Mixers as the one plugged in by USB (#1018): its gain may move even with
    /// other Mixers of its family on the network.
    public func connect(toUSBMixer mixer: FoundMixer) async {
        pickedUSBMixer = mixer
        use(mixer)
        await connect()
    }

    /// Whether Find Mixers asks which Mixer is plugged in by USB (#1018): more than one of the Ready family answered.
    public func asksForUSBMixer(among found: [FoundMixer]) -> Bool {
        guard checksUSBMixer(), let family else { return false }
        return found.filter { MixerFamily.reading(model: $0.identity.model) == family }.count > 1
    }

    /// The operator tapped `mixer` in Find Mixers, which listed `found` (#289, #1018): when Find Mixers asked for the
    /// one plugged in by USB, the tap picks it; otherwise it only links it, and the check after the Link decides.
    public func choose(_ mixer: FoundMixer, among found: [FoundMixer]) async {
        if asksForUSBMixer(among: found) {
            await connect(toUSBMixer: mixer)
        } else {
            use(mixer)
            await connect()
        }
    }

    /// Links to a Template's Mixer (#33): at its saved address first, then, if the Mixer there isn't the one named,
    /// wherever a Mixer with that network name answers on this network. Only while Mixer Link is offered (#365); the
    /// Template keeps its Mixer either way.
    public func follow(mixerAt templateAddress: String, named networkName: String?) async {
        guard isOffered else { return }
        // One Template load sends at most one mixer_link_failed, and none when it links (#97); another load under way
        // at the same time holds and sends its own.
        loads += 1
        let load = loads
        loadsUnderWay.insert(load)
        await linkToTemplateMixer(at: templateAddress, named: networkName, load: load)
        loadsUnderWay.remove(load)
        if let held = heldFailures.removeValue(forKey: load) {
            connectFailed(at: held.host, held.reason)
        }
        // Whichever Mixer that ended on is checked once (#1018).
        await checkUSBMixer()
    }

    private func linkToTemplateMixer(at templateAddress: String, named networkName: String?, load: Int) async {
        if !templateAddress.isEmpty {
            // A saved address, as a remembered one: unbound.
            foundOn = nil
            address = templateAddress
            connectingLoad = load
            await link.connect(to: address, usbChannelCount: usbChannelCount)
        }
        guard let networkName, link.identity?.networkName != networkName, let searched = await findMixers() else { return }
        // Found by name on one of the networks (#92): linked on that network. The first found, wired first.
        let mixer = searched.found.first { $0.identity.networkName == networkName }
        let found = mixer?.host ?? templateAddress
        // At the same address too when it was found on another network than the Link's (#92): unbound, that address may
        // reach another desk.
        let otherNetwork = mixer.map { $0.interface != nil && $0.interface?.name != link.interfaceName } ?? false
        guard found != address || link.identity == nil || otherNetwork, !found.isEmpty else { return }
        if let mixer { use(mixer) } else { address = found }
        connectingLoad = load
        await link.connect(to: found, on: interface(for: found), usbChannelCount: usbChannelCount)
    }

    /// Tries a Link that is down again (during a Take, say). A Link that's up, connecting or idle is left alone.
    public func retry() async {
        guard case .down = link.status, !address.isEmpty else { return }
        await linkAndCheck(to: address)
    }

    /// What the Ready input sends, from the last `ready`.
    @ObservationIgnored private var usbChannelCount = 0

    /// The Mixer's address, remembered between launches; observed, so Settings shows it (#556).
    public var address: String {
        didSet { store.set(address, forKey: Self.addressKey) }
    }

    /// Where the address has always been kept, so an update finds the Mixer the operator set before.
    static let addressKey = "mixerAddress"
}
#endif
