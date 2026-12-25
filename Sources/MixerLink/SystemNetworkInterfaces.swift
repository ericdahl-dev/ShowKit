#if canImport(Network)
import Foundation
import Network
import Synchronization

/// The device's interfaces as the system reports them (#92): each IPv4 address from `getifaddrs`, typed by a one-shot
/// NWPathMonitor (Wi-Fi, wired Ethernet, cellular…). `ScanPlan.make` decides which are searched.
public struct SystemNetworkInterfaces: NetworkInterfaceProvider {
    /// How long to wait for NWPathMonitor's first answer. Without it in time, interfaces are judged by name only, which
    /// costs only their label ("Other network").
    public var pathTimeout: Duration

    public init(pathTimeout: Duration = .milliseconds(200)) {
        self.pathTimeout = pathTimeout
    }

    public func interfaceFacts() async -> [InterfaceFact] {
        let types = await Self.pathTypes(timeout: pathTimeout)
        ScanLog.notice(types.isEmpty ? "path types: none (NWPathMonitor gave no path within \(pathTimeout)), so interfaces are judged by name"
                                     : "path types: \(types.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" })")
        return Self.addressFacts().map { fact in
            var fact = fact
            fact.pathType = types[fact.name]
            return fact
        }
    }

    /// Every IPv4 address of every interface, with its flags; no path types.
    static func addressFacts() -> [InterfaceFact] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var facts: [InterfaceFact] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET),
                  let netmask = entry.pointee.ifa_netmask else { continue }
            facts.append(InterfaceFact(name: String(cString: entry.pointee.ifa_name), address: text(address),
                                       netmask: text(netmask), flags: InterfaceFact.Flags(rawValue: UInt32(entry.pointee.ifa_flags)),
                                       pathType: nil))
        }
        return facts
    }

    /// Each interface NWPathMonitor lists, by name, from its first path; empty if none comes within `timeout`.
    static func pathTypes(timeout: Duration) async -> [String: InterfaceFact.PathType] {
        await withCheckedContinuation { continuation in
            let answer = Once(continuation)
            let monitor = NWPathMonitor()
            let queue = DispatchQueue(label: "ShowKit.SystemNetworkInterfaces")
            monitor.pathUpdateHandler = { path in
                answer.resume(with: Dictionary(path.availableInterfaces.map { ($0.name, InterfaceFact.PathType($0.type)) },
                                               uniquingKeysWith: { first, _ in first }))
                monitor.cancel()
            }
            monitor.start(queue: queue)
            let milliseconds = Int(timeout / .milliseconds(1))
            queue.asyncAfter(deadline: .now() + .milliseconds(milliseconds)) {
                answer.resume(with: [:])
                monitor.cancel()
            }
        }
    }

    private static func text(_ address: UnsafeMutablePointer<sockaddr>) -> String {
        address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
            var addr = $0.pointee.sin_addr
            var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &addr, &text, socklen_t(INET_ADDRSTRLEN))
            return String(cString: text)
        }
    }

    /// Resumes a continuation once: the first path or the timeout, whichever comes first.
    private final class Once: Sendable {
        private let continuation: Mutex<CheckedContinuation<[String: InterfaceFact.PathType], Never>?>

        init(_ continuation: CheckedContinuation<[String: InterfaceFact.PathType], Never>) {
            self.continuation = Mutex(continuation)
        }

        func resume(with value: [String: InterfaceFact.PathType]) {
            continuation.withLock { pending in
                pending?.resume(returning: value)
                pending = nil
            }
        }
    }
}

extension InterfaceFact.PathType {
    init(_ type: NWInterface.InterfaceType) {
        switch type {
        case .wifi: self = .wifi
        case .wiredEthernet: self = .wiredEthernet
        case .cellular: self = .cellular
        case .loopback: self = .loopback
        case .other: self = .other
        @unknown default: self = .other
        }
    }
}

extension ScanPlan {
    /// Every network the device can search for Mixers now (#92), labeled for this platform: "USB Ethernet" on an
    /// iPhone or iPad, "Ethernet" on a Mac.
    public static func current(_ provider: any NetworkInterfaceProvider = SystemNetworkInterfaces()) async -> ScanPlan {
        make(from: await provider.interfaceFacts(), isIOS: isIOS)
    }

    /// The network the device has `address` on now, as `current()` labels it (#118). Its type comes from the monitor
    /// `LinkInterfaces` keeps running, so the Link can ask on every renewal.
    static func network(at address: String) async -> NetworkInterface? {
        await LinkInterfaces.shared.firstPath()
        let facts = SystemNetworkInterfaces.addressFacts().map { fact in
            var fact = fact
            fact.pathType = LinkInterfaces.shared.interface(named: fact.name).map { InterfaceFact.PathType($0.type) }
            return fact
        }
        return network(at: address, in: facts, isIOS: isIOS)
    }

    private static var isIOS: Bool {
        #if os(iOS)
        true
        #else
        false
        #endif
    }
}
#endif
