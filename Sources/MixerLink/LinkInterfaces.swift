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

extension MixerEndpoint {
    /// The same Mixer on another of its ports, on the same network (the WING's OSC port, a detection probe).
    public func on(port: UInt16) -> MixerEndpoint {
        MixerEndpoint(host: host, port: port, interfaceName: interfaceName)
    }

    /// UDP for a connection to this endpoint, held to its interface when the system lists it (#92): a Mixer found on
    /// USB Ethernet is reached there, even with Wi-Fi on the same range. With no interface, or one the system no longer
    /// lists (unplugged since), the connection is unbound, as for a typed address, rather than failing.
    func udpParameters(lookup: (String) -> NWInterface? = { LinkInterfaces.shared.interface(named: $0) }) -> NWParameters {
        let parameters = NWParameters.udp
        if let interfaceName, let interface = lookup(interfaceName) {
            parameters.requiredInterface = interface
        }
        return parameters
    }
}
#endif
