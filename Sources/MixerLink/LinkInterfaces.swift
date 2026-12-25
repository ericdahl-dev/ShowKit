#if canImport(Network)
import Foundation
import Network
import Synchronization

/// The network interfaces the system lists now (#92), kept current by one NWPathMonitor that runs as long as the app
/// does, so a Link to a Mixer found on one network can be held to it by name. NWInterface has no public initializer:
/// a path monitor is the only way to get one.
final class LinkInterfaces: @unchecked Sendable {
    static let shared = LinkInterfaces()

    private let monitor = NWPathMonitor()
    /// Nil until the monitor's first path.
    private let listed = Mutex<[NWInterface]?>(nil)

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            self?.listed.withLock { $0 = path.availableInterfaces }
        }
        monitor.start(queue: DispatchQueue(label: "ShowKit.LinkInterfaces"))
    }

    /// The interface named `name` ("en2"), if the system lists it now.
    func interface(named name: String) -> NWInterface? {
        listed.withLock { $0?.first { $0.name == name } }
    }

    /// The names of the interfaces the system lists now.
    var names: [String] {
        listed.withLock { $0?.map(\.name) ?? [] }
    }

    /// Waits for the monitor's first path, at most `timeout`; at once when it already has one. Without it in time, a
    /// Link goes unbound, as a typed address does.
    func firstPath(timeout: Duration = .milliseconds(200)) async {
        let deadline = ContinuousClock.now + timeout
        while listed.withLock({ $0 == nil }), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// The network a Link's connection is actually held to (#92), recorded each time a connection is built: at connect and
/// on every rebuild. Nil while it's unbound, so the Link never reports a network its connection isn't on.
final class LinkBinding: Sendable {
    /// Finds an interface the system lists by name.
    let lookup: @Sendable (String) -> NWInterface?
    private let bound = Mutex<String?>(nil)
    /// Told the new interface (nil: unbound) each time a connection is built held to another one than before (#99 N4).
    private let changed = Mutex<(@Sendable (String?) -> Void)?>(nil)

    init(lookup: @escaping @Sendable (String) -> NWInterface? = { LinkInterfaces.shared.interface(named: $0) }) {
        self.lookup = lookup
    }

    /// The interface the last connection built is held to; nil when it's unbound.
    var interfaceName: String? { bound.withLock { $0 } }

    func record(_ interfaceName: String?) {
        let isChange = bound.withLock { bound in
            defer { bound = interfaceName }
            return bound != interfaceName
        }
        if isChange, let tell = changed.withLock({ $0 }) { tell(interfaceName) }
    }

    /// Tells `onChange` each later change of the interface; from whichever thread builds the connection.
    func onChange(_ onChange: @escaping @Sendable (String?) -> Void) {
        changed.withLock { $0 = onChange }
    }
}

/// A driver that can tell which of the device's networks its connection uses now (#118).
protocol LinkNetworkReading: Sendable {
    /// Nil when it can't be read. Reading it changes nothing about the connection.
    func linkNetwork() async -> NetworkInterface?
}

extension XAirDriver: LinkNetworkReading {
    func linkNetwork() async -> NetworkInterface? { await client.linkNetwork() }
}

extension X32Driver: LinkNetworkReading {
    func linkNetwork() async -> NetworkInterface? { await client.linkNetwork() }
}

/// Its OSC connection's, which the reads go over, never the knock's.
extension WingDriver: LinkNetworkReading {
    func linkNetwork() async -> NetworkInterface? { await client.linkNetwork() }
}

extension DetectingMixerDriver: LinkNetworkReading {
    /// The found Mixer's connection's; nil until one has been found.
    func linkNetwork() async -> NetworkInterface? {
        await (foundDriverIfAny as? any LinkNetworkReading)?.linkNetwork()
    }
}

extension MixerEndpoint {
    /// The same Mixer on another of its ports, on the same network (the WING's OSC port, a detection probe).
    public func on(port: UInt16) -> MixerEndpoint {
        var endpoint = self
        endpoint.port = port
        return endpoint
    }

    /// UDP for a connection to this endpoint, held to its interface when the system lists it (#92): a Mixer found on
    /// USB Ethernet is reached there, even with Wi-Fi on the same range. With no interface, or one the system no longer
    /// lists (unplugged since), the connection is unbound, as for a typed address, rather than failing. Either way it's
    /// recorded in `binding`, unless `records` is false: a short-lived connection beside the Link's own (the WING's
    /// knock) mustn't speak for it. `lookup` defaults to the binding's, else the system's list.
    func udpParameters(lookup: ((String) -> NWInterface?)? = nil, records: Bool = true) -> NWParameters {
        let find: (String) -> NWInterface?
        if let lookup {
            find = lookup
        } else if let own = binding?.lookup {
            find = own
        } else {
            find = { LinkInterfaces.shared.interface(named: $0) }
        }
        let parameters = NWParameters.udp
        var held: String?
        if let interfaceName, let interface = find(interfaceName) {
            parameters.requiredInterface = interface
            held = interface.name
        }
        if records { binding?.record(held) }
        return parameters
    }
}
#endif
