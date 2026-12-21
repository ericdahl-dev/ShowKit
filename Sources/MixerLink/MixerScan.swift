#if canImport(Network)
import Foundation
import OSC
import Synchronization

/// A mixer that answered Find mixers.
public struct FoundMixer: Equatable, Sendable, Identifiable {
    /// Its IPv4 address, as the Mixer Link takes it.
    public var host: String
    public var identity: MixerIdentity
    /// The network that found it (#92); nil from `MixerScanner.scan(hosts:)`, which searches one network unbound. One
    /// Mixer answering on two networks is two `FoundMixer`s, one per network: nothing it answers proves they're the same
    /// desk (#89).
    public var interface: NetworkInterface?

    /// Its network and address, such as "en2/192.168.1.50": unique in one scan's results.
    public var id: String { "\(interface?.name ?? "")/\(host)" }

    public init(host: String, identity: MixerIdentity, interface: NetworkInterface? = nil) {
        self.host = host
        self.identity = identity
        self.interface = interface
    }
}

/// What one network's search did (#1471): why it ended, and what it sent and read. A search that finds nothing says
/// here whether it never sent, sent and heard nothing, or heard replies no probe could read.
public struct NetworkScanOutcome: Equatable, Sendable {
    public enum End: Equatable, Sendable {
        /// Sent every query (or tried to) and listened until the scan's time was up.
        case listened
        /// The system gave no socket; the errno.
        case noSocket(errno: Int32)
        /// The interface is gone (unplugged since the plan was made): nothing sent, never asked unbound.
        case interfaceGone(String)
        /// The system refused to hold the socket to the interface (`IP_BOUND_IF`); the errno. Nothing sent.
        case notBound(String, errno: Int32)
    }

    /// The interface searched; nil for the one-network search, held to no interface.
    public var interfaceName: String?
    public var end: End
    /// The socket's own UDP port, which the Mixers answer to; nil before the first query is sent.
    public var localPort: UInt16?
    /// Queries the system accepted.
    public var sent: Int
    /// Queries the system refused, counted by errno (65 is EHOSTUNREACH, which Local Network privacy gives).
    public var sendFailures: [Int32: Int]
    /// Reads that failed for a reason other than "nothing to read yet", counted by errno.
    public var readFailures: [Int32: Int]
    /// Datagrams read, from anyone.
    public var datagrams: Int
    /// Datagrams a probe read as a Mixer.
    public var identified: Int

    public init(interfaceName: String?, end: End, localPort: UInt16? = nil, sent: Int = 0, sendFailures: [Int32: Int] = [:],
                readFailures: [Int32: Int] = [:], datagrams: Int = 0, identified: Int = 0) {
        self.interfaceName = interfaceName
        self.end = end
        self.localPort = localPort
        self.sent = sent
        self.sendFailures = sendFailures
        self.readFailures = readFailures
        self.datagrams = datagrams
        self.identified = identified
    }
}

/// A Find Mixers search's Mixers, and what each network's search did (#1471).
public struct ScanReport: Equatable, Sendable {
    public var found: [FoundMixer]
    /// One per network searched, in the plan's order; one for the one-network search.
    public var networks: [NetworkScanOutcome]

    public init(found: [FoundMixer], networks: [NetworkScanOutcome]) {
        self.found = found
        self.networks = networks
    }
}

/// Asks many addresses at once who they are, each family's way, and lists the Mixers that answer (#289, #199, #442).
/// Unicast only, from one UDP socket, paced, then listens for `timeout` after the last query. It sends nothing but
/// each family's probe (`/xinfo` for the X-Air and the X32).
public enum MixerScanner {
    /// Every family's port: each address is asked on all of them.
    public static var defaultPorts: [UInt16] { MixerFamily.probes.map(\.port) }

    public static func scan(hosts: [String], probes: [MixerProbe] = MixerFamily.probes, timeout: Duration = .seconds(1)) async -> [FoundMixer] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: scanBlocking(hosts: hosts, probes: probes, timeout: timeout))
            }
        }
    }

    /// Asks `/xinfo` on each of `ports`.
    public static func scan(hosts: [String], ports: [UInt16], timeout: Duration = .seconds(1)) async -> [FoundMixer] {
        await scan(hosts: hosts, probes: ports.map(MixerProbe.xinfo), timeout: timeout)
    }

    /// Searches every network in `plan` at the same time (#92), each from its own socket bound to its interface
    /// (`IP_BOUND_IF`), so a reply belongs to the network that read it and two networks on the same range stay apart.
    /// Each network is paced on its own (ARP is per interface); all of them listen until `timeout` after the last
    /// query on any of them, so two networks take about as long as one. A network whose interface is gone is skipped,
    /// never asked unbound. Results are listed in the plan's order (wired first), then by address.
    public static func scan(_ plan: ScanPlan, probes: [MixerProbe] = MixerFamily.probes, timeout: Duration = .seconds(1)) async -> [FoundMixer] {
        let listening = ListenDeadline(senders: plan.networks.count, timeout: timeout)
        return await withTaskGroup(of: (index: Int, found: [FoundMixer]).self) { group in
            for (index, network) in plan.networks.enumerated() {
                group.addTask {
                    let found = await onScanQueue {
                        scanBlocking(hosts: network.range.hosts, probes: probes, boundTo: network.interface.name, listening: listening)
                    }
                    return (index, found.map { FoundMixer(host: $0.host, identity: $0.identity, interface: network.interface) })
                }
            }
            var results: [(index: Int, found: [FoundMixer])] = []
            for await result in group { results.append(result) }
            return results.sorted { $0.index < $1.index }.flatMap(\.found)
        }
    }

    /// Asks `/xinfo` on each of `ports`, on every network in `plan`.
    public static func scan(_ plan: ScanPlan, ports: [UInt16], timeout: Duration = .seconds(1)) async -> [FoundMixer] {
        await scan(plan, probes: ports.map(MixerProbe.xinfo), timeout: timeout)
    }

    /// `scan(hosts:probes:timeout:)`, with what the search did.
    public static func report(hosts: [String], probes: [MixerProbe] = MixerFamily.probes, timeout: Duration = .seconds(1)) async -> ScanReport {
        ScanReport(found: await scan(hosts: hosts, probes: probes, timeout: timeout), networks: [])
    }

    /// `scan(hosts:ports:timeout:)`, with what the search did.
    public static func report(hosts: [String], ports: [UInt16], timeout: Duration = .seconds(1)) async -> ScanReport {
        await report(hosts: hosts, probes: ports.map(MixerProbe.xinfo), timeout: timeout)
    }

    /// `scan(_:probes:timeout:)`, with what each network's search did.
    public static func report(_ plan: ScanPlan, probes: [MixerProbe] = MixerFamily.probes, timeout: Duration = .seconds(1)) async -> ScanReport {
        ScanReport(found: await scan(plan, probes: probes, timeout: timeout), networks: [])
    }

    /// `scan(_:ports:timeout:)`, with what each network's search did.
    public static func report(_ plan: ScanPlan, ports: [UInt16], timeout: Duration = .seconds(1)) async -> ScanReport {
        await report(plan, probes: ports.map(MixerProbe.xinfo), timeout: timeout)
    }

    private static func onScanQueue<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
        }
    }

    private static func scanBlocking(hosts: [String], probes: [MixerProbe], timeout: Duration) -> [FoundMixer] {
        scanBlocking(hosts: hosts, probes: probes, boundTo: nil, listening: ListenDeadline(senders: 1, timeout: timeout))
    }

    /// Asks `hosts` from one socket, bound to the interface named `interfaceName` when there is one, and lists who
    /// answered, by address. Tells `listening` when its last query is sent, and listens until it says to stop.
    private static func scanBlocking(hosts: [String], probes: [MixerProbe], boundTo interfaceName: String?,
                                     listening: ListenDeadline) -> [FoundMixer] {
        var sending = true
        defer { if sending { listening.doneSending() } }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        if let interfaceName {
            // Gone (unplugged since the plan was made), or the system refused: skip it rather than ask unbound.
            var index = Int32(bitPattern: if_nametoindex(interfaceName))
            guard index != 0,
                  setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &index, socklen_t(MemoryLayout<Int32>.size)) == 0 else { return [] }
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)

        var found: [String: MixerIdentity] = [:]
        // Paced, about 2 ms an address: each query to a new address also makes the system look the address up (ARP),
        // and a burst of a thousand lookups is dropped on Wi-Fi, so a cold scan finds nothing (seen on the XR18).
        for host in hosts {
            for probe in probes { send(probe.request, to: host, port: probe.port, on: fd) }
            let paced = ContinuousClock.now + .milliseconds(2)
            collect(on: fd, probes: probes, into: &found) { ContinuousClock.now < paced }
        }
        sending = false
        listening.doneSending()
        collect(on: fd, probes: probes, into: &found) { !listening.isOver }
        return found
            .map { FoundMixer(host: $0.key, identity: $0.value) }
            .sorted { (ScanRange.parse($0.host) ?? 0) < (ScanRange.parse($1.host) ?? 0) }
    }

    private static func send(_ query: [UInt8], to host: String, port: UInt16, on fd: Int32) {
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { return }
        // A full send buffer (EAGAIN) waits until it can send, or the query would be lost. Any other failure (no
        // route, the host is down) just means that address won't answer.
        while true {
            let sent = query.withUnsafeBytes { bytes in
                withUnsafePointer(to: &address) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(fd, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
            guard sent < 0, errno == EAGAIN else { return }
            var writable = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard poll(&writable, 1, 50) > 0 else { return }
        }
    }

    /// Reads replies while `keepGoing`, keyed by the address they came from. A reply is read by the probe for the port
    /// it came from, or by any probe that can read it.
    private static func collect(on fd: Int32, probes: [MixerProbe], into found: inout [String: MixerIdentity], while keepGoing: () -> Bool) {
        var buffer = [UInt8](repeating: 0, count: 2048)
        while keepGoing() {
            var from = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buffer, buffer.count, 0, $0, &length) }
            }
            guard count > 0 else {
                usleep(2_000)
                continue
            }
            let reply = Array(buffer[0..<count])
            let port = UInt16(bigEndian: from.sin_port)
            let readers = probes.filter { $0.port == port } + probes.filter { $0.port != port }
            guard let identity = readers.lazy.compactMap({ $0.identity(reply) }).first else { continue }
            var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &from.sin_addr, &text, socklen_t(INET_ADDRSTRLEN))
            found[String(cString: text)] = identity
        }
    }
}

/// When a scan's networks stop listening (#92): `timeout` after the last query on any of them, once every network has
/// sent its last.
private final class ListenDeadline: Sendable {
    private struct State {
        var senders: Int
        var lastSent: ContinuousClock.Instant?
    }

    private let state: Mutex<State>
    private let timeout: Duration

    init(senders: Int, timeout: Duration) {
        state = Mutex(State(senders: senders))
        self.timeout = timeout
    }

    /// One network sent its last query (or has none to send).
    func doneSending() {
        state.withLock {
            $0.senders -= 1
            $0.lastSent = ContinuousClock.now
        }
    }

    var isOver: Bool {
        state.withLock { state in
            guard state.senders <= 0, let lastSent = state.lastSent else { return false }
            return ContinuousClock.now >= lastSent + timeout
        }
    }
}

extension ScanRange {
    /// The range around the device's own IPv4 network: Wi-Fi or Ethernet, the first that is up and not loopback.
    /// Nil with no such network (Wi-Fi off, say). It searches one network only: a mixer on a second one (USB Ethernet
    /// next to Wi-Fi) is never found.
    @available(*, deprecated, message: "Use ScanPlan.current() to search every network (#92)")
    public static func currentNetwork() -> ScanRange? { firstSystemNetwork() }

    /// `currentNetwork()` without the deprecation, for `MixerSession`'s old initializer.
    @usableFromInline
    static func firstSystemNetwork() -> ScanRange? { firstNetwork(from: SystemNetworkInterfaces.addressFacts()) }
}
#endif
