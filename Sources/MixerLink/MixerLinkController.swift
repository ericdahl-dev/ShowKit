#if canImport(Network)
import Foundation
import Observation

/// The network the Mixer Link's connection is held to, or uses while held to none (#118), as the status names it
/// (ShowKit #104).
public struct MixerLinkPath: Equatable, Sendable {
    /// The network as Find Mixers labels it ("Wi-Fi", "USB Ethernet", "Ethernet"), or nil when the status names none:
    /// a Link held to no network (a typed or remembered address, or one whose network is gone) until the one it uses is
    /// read (#118), or one on a network Find Mixers calls "Other network" or leaves out.
    public var networkLabel: String?

    /// The path of a Link on `interface`, or on none it can name when nil.
    public init(interface: NetworkInterface?) {
        networkLabel = interface.flatMap { $0.kind == .other ? nil : $0.label }
    }

    /// A Link held to no network, and not known to use one: the status names none.
    public static let unbound = MixerLinkPath(interface: nil)

    /// Before #104 every Link read as Wi-Fi, whatever its network.
    @available(*, deprecated, message: "A Link names the network it is held to: use MixerLinkPath(interface:), or .unbound")
    public static let wifi = MixerLinkPath(label: "Wi-Fi")

    /// The network's label, or "" when the status names none.
    @available(*, deprecated, message: "Use networkLabel, which is nil when no network is named: leave the network out then")
    public var name: String { networkLabel ?? "" }

    private init(label: String) { networkLabel = label }
}

public enum MixerLinkStatus: Equatable, Sendable {
    case idle
    case connecting(host: String)
    case up(MixerIdentity, path: MixerLinkPath)
    case down(MixerLinkProblem)
}

/// The Mixer Link as the app sees it: connect by typed address, then status and Sources.
@MainActor
@Observable
public final class MixerLinkController {
    public private(set) var status: MixerLinkStatus = .idle
    /// One Source per USB Channel while the Link is up. Empty otherwise.
    public private(set) var sources: [Source] = []
    /// What the identified Mixer sends over USB, while the Link is up. Nil otherwise.
    public private(set) var capabilities: MixerCapabilities?

    /// The linked Mixer's gain control for auto-gain (#155), while the Link is up and its driver can set gain.
    public var gainControl: (any GainControl)? {
        identity != nil ? driver?.gainControl : nil
    }

    /// The identified Mixer, while the Link is up.
    public var identity: MixerIdentity? {
        if case .up(let identity, _) = status { identity } else { nil }
    }

    /// The address the Link is up to, without a port ("10.0.0.20"), while it is up: which of two Mixers of one kind
    /// is linked (#1018).
    public var host: String? { identity != nil ? connectedHost : nil }
    @ObservationIgnored private var connectedHost: String?

    /// The network interface the Link's connection is held to ("en2"), while it is up (#92): nil when it wasn't given
    /// one, or when the system doesn't list it and the connection went unbound. Never a network the connection isn't on.
    /// Observed: a rebuild that drops the network, or takes it back, redraws what shows it (#99 N4).
    ///
    /// It can trail the binding by one main-actor hop: a rebuild records its network in the binding from whichever thread
    /// builds it, and this changes only once that news reaches the main actor. Until then it names the network the
    /// connection was held to before the rebuild.
    public var interfaceName: String? { identity != nil ? boundInterfaceName : nil }
    /// What the binding last recorded, kept here so views observe it.
    private var boundInterfaceName: String?
    @ObservationIgnored private var binding: LinkBinding?
    /// The network the Link was asked to use, with the label Find Mixers gave it (#104); nil for a typed address.
    ///
    /// Kept by name only: another adapter plugged in later under the same interface name ("en2") keeps the label Find
    /// Mixers recorded for the first one, until the next connect.
    @ObservationIgnored private var requestedInterface: NetworkInterface?

    /// The network a connection held to none uses, as last read from it (#118): for the status only, never for
    /// `interfaceName`. Forgotten when the Link goes down or its binding changes, since the next connection may be on
    /// another one.
    @ObservationIgnored private var usedInterface: NetworkInterface?

    /// The path the status names: the requested network while the connection is held to it (#104), the one it uses while
    /// it's held to none (#118), else none.
    private var path: MixerLinkPath {
        guard let boundInterfaceName else { return MixerLinkPath(interface: usedInterface) }
        guard let requestedInterface, boundInterfaceName == requestedInterface.name else { return .unbound }
        return MixerLinkPath(interface: requestedInterface)
    }

    /// The binding recorded another interface: a rebuild dropped the network or took it back (#99 N4).
    private func bindingChanged(to interfaceName: String?) {
        guard interfaceName != boundInterfaceName else { return }
        boundInterfaceName = interfaceName
        usedInterface = nil
        if case .up(let identity, let shown) = status, shown != path { status = .up(identity, path: path) }
    }

    /// Reads which network the connection uses, for the status of a Link held to none (#118).
    private func readNetwork(of driver: any MixerDriver) async {
        let network = await (driver as? any LinkNetworkReading)?.linkNetwork()
        guard !Task.isCancelled, case .up(let identity, let shown) = status else { return }
        usedInterface = network
        if shown != path { status = .up(identity, path: path) }
    }
    @ObservationIgnored private let listsInterface: @Sendable (String) -> Bool

    @ObservationIgnored private var driver: (any MixerDriver)?
    @ObservationIgnored private let timeout: Duration
    @ObservationIgnored private let renewEvery: Duration
    /// Told once each time `connect` brings the Link up: a new connection, never a renewal bringing a dropped Link
    /// back (ADR 0007, #1026).
    @ObservationIgnored public var onConnected: (MixerIdentity) -> Void = { _ in }
    /// Told when `connect` gives up on its first try at `address`, after its own busy-port retries: never by the
    /// keep-trying loop that follows, by a renewal or by re-reading Sources, so a Link that was up and drops isn't a
    /// failed connect (#97). The address is for the session's once-per-chain check only; it is never sent.
    @ObservationIgnored public var onConnectFailed: (_ address: String, MixerLinkProblem) -> Void = { _, _ in }
    @ObservationIgnored private let retryDelay: Duration
    @ObservationIgnored private let makeDriver: @Sendable (MixerEndpoint, Duration) -> any MixerDriver

    public init(
        timeout: Duration = .seconds(1.5),
        renewEvery: Duration = .seconds(5),
        // How long connecting waits before trying a busy port again (#655).
        retryDelay: Duration = .milliseconds(50),
        // X-Air or X32: whichever answers at the address (#199).
        makeDriver: @escaping @Sendable (MixerEndpoint, Duration) -> any MixerDriver = { DetectingMixerDriver(endpoint: $0, timeout: $1) },
        // Whether the system lists an interface by name (#92); nil asks the system. A test passes its own. Last, so a
        // trailing closure is still `makeDriver`.
        listsInterface: (@Sendable (String) -> Bool)? = nil
    ) {
        self.timeout = timeout
        self.renewEvery = renewEvery
        self.retryDelay = retryDelay
        self.listsInterface = listsInterface ?? { LinkInterfaces.shared.interface(named: $0) != nil }
        self.makeDriver = makeDriver
    }

    /// Connects to the Mixer at `address` on `interface`, the network Find Mixers found it on (#92), and names that
    /// network in the status while the connection is held to it (#104). Otherwise as `connect(to:interfaceName:usbChannelCount:)`.
    public func connect(to address: String, on interface: NetworkInterface?, usbChannelCount: Int) async {
        await connect(to: address, interface: interface, interfaceName: interface?.name, usbChannelCount: usbChannelCount)
    }

    /// Connects to the Mixer at `address` ("10.0.0.20" or "10.0.0.20:10024") and reads its Sources. With no port,
    /// the default driver tries the X-Air's and the X32's. `interfaceName` is the network the Mixer was found on, when
    /// Find Mixers found it (#92); nil for an address typed or remembered.
    ///
    /// `usbChannelCount` is what the Ready device sends. With nothing Ready (0), as many Sources
    /// are read as the identified Mixer sends over USB, if its driver knows.
    ///
    /// Given only an interface's name, the Link is held to it as before, but the status names no network: there is no
    /// label for it. `connect(to:on:usbChannelCount:)` gives one.
    public func connect(to address: String, interfaceName: String? = nil, usbChannelCount: Int) async {
        await connect(to: address, interface: nil, interfaceName: interfaceName, usbChannelCount: usbChannelCount)
    }

    private func connect(to address: String, interface: NetworkInterface?, interfaceName: String?, usbChannelCount: Int) async {
        liveTasks.forEach { $0.cancel() }
        liveTasks = []
        driver = nil
        capabilities = nil
        pendingUSBChannelCount = nil
        connects += 1
        let connect = connects
        guard var endpoint = MixerEndpoint(parsing: address) else {
            sources = []
            status = .down(.invalidAddress(address))
            onConnectFailed(address, .invalidAddress(address))
            return
        }
        status = .connecting(host: endpoint.host)
        connectedHost = endpoint.host
        sources = []
        if interfaceName != nil {
            // The connection is held to that network by name (#92), so the system's list of interfaces is needed first.
            await LinkInterfaces.shared.firstPath()
            // A newer connect owns the Link now.
            guard connect == connects else { return }
        }
        // Only a network the system lists; otherwise unbound, and reported as none. Each connection the driver builds
        // records what it's held to in the binding, at connect and on every rebuild.
        let binding = LinkBinding()
        endpoint.interfaceName = interfaceName.flatMap { listsInterface($0) ? $0 : nil }
        binding.record(endpoint.interfaceName)
        endpoint.binding = binding
        self.binding = binding
        requestedInterface = interface?.name == endpoint.interfaceName ? interface : nil
        boundInterfaceName = endpoint.interfaceName
        usedInterface = nil
        binding.onChange { [weak self, weak binding] _ in
            Task { @MainActor in
                // Only the Link's current binding speaks for it, and only what it holds now: these hops aren't ordered,
                // so a quick unplug and replug mustn't end on the older one.
                guard let self, let binding, self.binding === binding else { return }
                self.bindingChanged(to: binding.interfaceName)
            }
        }
        let driver = makeDriver(endpoint, timeout)
        do throws(MixerLinkProblem) {
            var attempts = 1
            var identity: MixerIdentity
            while true {
                do {
                    identity = try await driver.identify()
                    break
                } catch {
                    // Trying again gets a new socket only because `DetectingMixerDriver.identify()` builds new probe
                    // drivers on each call while it hasn't chosen one: don't swap in a long-lived driver here.
                    guard error.isPassing, attempts < Self.identifyTries else { throw error }
                    try? await Task.sleep(for: retryDelay)
                    // A newer connect owns the Link now.
                    guard connect == connects else { return }
                    guard !Task.isCancelled else { throw error }
                    attempts += 1
                }
            }
            // A newer connect owns the Link now.
            guard connect == connects else { return }
            let capabilities = driver.capabilities(for: identity)
            let count = usbChannelCount > 0 ? usbChannelCount : capabilities.usbChannelCount ?? 0
            let read = try await Self.sources(from: driver, capabilities: capabilities, usbChannelCount: count)
            guard connect == connects else { return }
            sources = read
            // A device Ready while connecting asked for its own count; read that instead.
            if let pending = pendingUSBChannelCount, pending != sources.count {
                let read = try await Self.sources(from: driver, capabilities: capabilities, usbChannelCount: pending)
                guard connect == connects else { return }
                sources = read
            }
            pendingUSBChannelCount = nil
            self.driver = driver
            self.capabilities = capabilities
            wantedUSBChannelCount = sources.count
            status = .up(identity, path: path)
            startLiveUpdates(driver)
            onConnected(identity)
        } catch {
            guard connect == connects else { return }
            fail(error)
            onConnectFailed(address, error)
            keepTrying(driver, usbChannelCount: usbChannelCount, connect: connect)
        }
    }

    /// After a connect the Mixer didn't answer, tries again every `renewEvery` until it does, then links as `connect`
    /// would have (#1209): a Mixer switched on or joining the network after Connect links without another press. A
    /// newer `connect` stops it.
    private func keepTrying(_ driver: any MixerDriver, usbChannelCount: Int, connect: Int) {
        liveTasks = [
            Task { [weak self, renewEvery] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: renewEvery)
                    guard let self, connect == self.connects, !Task.isCancelled else { return }
                    do throws(MixerLinkProblem) {
                        let identity = try await driver.identify()
                        let capabilities = driver.capabilities(for: identity)
                        let count = usbChannelCount > 0 ? usbChannelCount : capabilities.usbChannelCount ?? 0
                        let sources = try await Self.sources(from: driver, capabilities: capabilities, usbChannelCount: count)
                        guard connect == self.connects, !Task.isCancelled else { return }
                        self.sources = sources
                        self.driver = driver
                        self.capabilities = capabilities
                        self.wantedUSBChannelCount = sources.count
                        self.status = .up(identity, path: self.path)
                        self.startLiveUpdates(driver)
                        self.onConnected(identity)
                        return
                    } catch {
                        guard connect == self.connects, !Task.isCancelled else { return }
                        if self.status != .down(error) { self.status = .down(error) }
                    }
                }
            },
        ]
    }

    /// Re-reads the Sources for a new USB Channel count, such as after a different device is
    /// Ready. While connecting, the count is remembered for when the Mixer answers; while the Link
    /// is down or idle this does nothing.
    public func refreshSources(usbChannelCount: Int) async {
        guard usbChannelCount > 0 else { return }
        if case .connecting = status {
            pendingUSBChannelCount = usbChannelCount
            return
        }
        guard let driver, let capabilities, identity != nil, usbChannelCount != sources.count else { return }
        do {
            sources = try await Self.sources(from: driver, capabilities: capabilities, usbChannelCount: usbChannelCount)
            wantedUSBChannelCount = sources.count
        } catch {
            fail(error)
        }
    }

    @ObservationIgnored private var pendingUSBChannelCount: Int?
    /// Counts calls to `connect`, so one still waiting on the Mixer leaves the Link alone once a newer one took over.
    @ObservationIgnored private var connects = 0
    /// How many times connecting tries to identify the Mixer while its port is busy (#655).
    private static let identifyTries = 3
    @ObservationIgnored private var liveTasks: [Task<Void, Never>] = []

    /// Keeps the Sources current: renews the Mixer's live updates and applies the changes it pushes.
    private func startLiveUpdates(_ driver: any MixerDriver) {
        liveTasks.forEach { $0.cancel() }
        let changes = driver.sourceChanges()
        liveTasks = [
            Task { [weak self] in
                for await change in changes { self?.apply(change) }
            },
            Task { [weak self, renewEvery] in
                while !Task.isCancelled {
                    guard let self else { return }
                    await self.renew(driver)
                    try? await Task.sleep(for: renewEvery)
                }
            },
        ]
    }

    /// One renewal. A Mixer that doesn't answer takes the Link down; one that answers while the Link is
    /// down brings it back up, with the Sources read again since renames may have been missed. Either way the network the
    /// connection uses is read again (#118): the first renewal comes right after connecting.
    private func renew(_ driver: any MixerDriver) async {
        do {
            try await driver.renewLiveUpdates()
            guard identity == nil else { return await readNetwork(of: driver) }
            let identity = try await driver.identify()
            let capabilities = driver.capabilities(for: identity)
            let sources = try await Self.sources(from: driver, capabilities: capabilities, usbChannelCount: wantedUSBChannelCount)
            guard !Task.isCancelled else { return }
            self.sources = sources
            self.driver = driver
            self.capabilities = capabilities
            status = .up(identity, path: path)
            await readNetwork(of: driver)
        } catch {
            guard !Task.isCancelled else { return }
            fail(error)
        }
    }

    /// How many Sources to read again when the Link comes back.
    @ObservationIgnored private var wantedUSBChannelCount = 0

    private func apply(_ change: SourceChange) {
        guard sources.indices.contains(change.usbChannel - 1) else { return }
        var source = sources[change.usbChannel - 1]
        if let name = change.name {
            source.name = name.isEmpty ? Source.fallback(usbChannel: change.usbChannel).name : name
            source.hasMixerName = !name.isEmpty
        }
        if let color = change.color { source.color = color }
        if let routedFrom = change.routedFrom { source.routedFrom = routedFrom }
        var updated = sources
        updated[change.usbChannel - 1] = source
        // One channel's new name can change how the others show (a clash starts or ends), so every display name is decided again.
        ChannelDisplayNames.apply(to: &updated, family: driver?.channelNameFamily ?? .other)
        sources = updated
    }

    /// One Source per USB Channel: named by the driver as far as the Mixer's capabilities allow,
    /// "USB NN" after that.
    private static func sources(
        from driver: any MixerDriver, capabilities: MixerCapabilities, usbChannelCount: Int
    ) async throws(MixerLinkProblem) -> [Source] {
        let named = min(usbChannelCount, capabilities.nameableUSBChannelCount)
        var sources = try await driver.sources(usbChannelCount: named)
        if sources.count < usbChannelCount {
            sources += (sources.count + 1...usbChannelCount).map { Source.fallback(usbChannel: $0) }
        }
        // The USB Channels the Mixer can't name are part of the list too: "USB 05" is a final name like any other.
        ChannelDisplayNames.apply(to: &sources, family: driver.channelNameFamily)
        return sources
    }

    private func fail(_ problem: MixerLinkProblem) {
        pendingUSBChannelCount = nil
        driver = nil
        capabilities = nil
        sources = []
        usedInterface = nil
        status = .down(problem)
    }
}

extension MixerEndpoint {
    /// Parses "host" or "host:port". The host must be an IPv4 address or a host name.
    public init?(parsing text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2 else { return nil }
        let host = String(parts[0])
        var port = MixerEndpoint.defaultPort
        if parts.count == 2 {
            guard let parsed = UInt16(parts[1]), parsed > 0 else { return nil }
            port = parsed
        }
        guard Self.isValidHost(host) else { return nil }
        self.init(host: host, port: port)
    }

    private static func isValidHost(_ host: String) -> Bool {
        guard !host.isEmpty else { return false }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        if host.allSatisfy({ $0.isNumber || $0 == "." }) {
            return octets.count == 4 && octets.allSatisfy { UInt8($0) != nil }
        }
        // A host name such as "xr18.local": letters, digits, hyphens and dots.
        return octets.allSatisfy { label in
            !label.isEmpty && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }
}
#endif
