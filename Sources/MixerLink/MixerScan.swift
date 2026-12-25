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

    /// What Find Mixers shows when it found nothing and the system refused a network's reads with EPERM (#119); nil
    /// otherwise. The known cause was a missing app entitlement (ShowRecorder #1471), which no setting fixes, and the
    /// Mixer Link still connected.
    public var repliesBlockedNote: String? {
        guard found.isEmpty, networks.contains(where: { $0.readFailures[EPERM] != nil }) else { return nil }
        return "Find Mixers was blocked from reading replies, so it can't tell if a Mixer answered. Enter the Mixer's IP address instead."
    }
}

/// Asks many addresses at once who they are, each family's way, and lists the Mixers that answer (#289, #199, #442).
/// Unicast only, from one UDP socket, paced, then listens for `timeout` after the last query. It sends nothing but
/// each family's probe (`/xinfo` for the X-Air and the X32).
public enum MixerScanner {
    /// Every family's port: each address is asked on all of them.
    public static var defaultPorts: [UInt16] { MixerFamily.probes.map(\.port) }

    public static func scan(hosts: [String], probes: [MixerProbe] = MixerFamily.probes, timeout: Duration = .seconds(1)) async -> [FoundMixer] {
        await report(hosts: hosts, probes: probes, timeout: timeout).found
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
        await report(plan, probes: probes, timeout: timeout).found
    }

    /// Asks `/xinfo` on each of `ports`, on every network in `plan`.
    public static func scan(_ plan: ScanPlan, ports: [UInt16], timeout: Duration = .seconds(1)) async -> [FoundMixer] {
        await scan(plan, probes: ports.map(MixerProbe.xinfo), timeout: timeout)
    }

    /// `scan(hosts:probes:timeout:)`, with what the search did (#1471): one outcome, held to no interface.
    public static func report(hosts: [String], probes: [MixerProbe] = MixerFamily.probes, timeout: Duration = .seconds(1)) async -> ScanReport {
        let searched = await onScanQueue {
            scanBlocking(hosts: hosts, probes: probes, boundTo: nil, listening: ListenDeadline(senders: 1, timeout: timeout))
        }
        return ScanReport(found: searched.found, networks: [searched.outcome])
    }

    /// `scan(hosts:ports:timeout:)`, with what the search did.
    public static func report(hosts: [String], ports: [UInt16], timeout: Duration = .seconds(1)) async -> ScanReport {
        await report(hosts: hosts, probes: ports.map(MixerProbe.xinfo), timeout: timeout)
    }

    /// `scan(_:probes:timeout:)`, with what each network's search did (#1471), in the plan's order.
    public static func report(_ plan: ScanPlan, probes: [MixerProbe] = MixerFamily.probes, timeout: Duration = .seconds(1)) async -> ScanReport {
        if plan.networks.isEmpty { ScanLog.notice("scan: nothing to search, the plan has no networks") }
        let listening = ListenDeadline(senders: plan.networks.count, timeout: timeout)
        return await withTaskGroup(of: (index: Int, found: [FoundMixer], outcome: NetworkScanOutcome).self) { group in
            for (index, network) in plan.networks.enumerated() {
                group.addTask {
                    let searched = await onScanQueue {
                        scanBlocking(hosts: network.range.hosts, probes: probes, boundTo: network.interface.name, listening: listening)
                    }
                    let found = searched.found.map { FoundMixer(host: $0.host, identity: $0.identity, interface: network.interface) }
                    return (index, found, searched.outcome)
                }
            }
            var results: [(index: Int, found: [FoundMixer], outcome: NetworkScanOutcome)] = []
            for await result in group { results.append(result) }
            results.sort { $0.index < $1.index }
            return ScanReport(found: results.flatMap(\.found), networks: results.map(\.outcome))
        }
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

    /// Asks `hosts` from one socket, bound to the interface named `interfaceName` when there is one, and lists who
    /// answered, by address, with what the search did. Tells `listening` when its last query is sent, and listens
    /// until it says to stop.
    private static func scanBlocking(hosts: [String], probes: [MixerProbe], boundTo interfaceName: String?,
                                     listening: ListenDeadline) -> (found: [FoundMixer], outcome: NetworkScanOutcome) {
        let label = interfaceName ?? "unbound"
        var outcome = NetworkScanOutcome(interfaceName: interfaceName, end: .listened)
        var sending = true
        defer { if sending { listening.doneSending() } }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else {
            let code = errno
            ScanLog.error("\(label): socket() failed, errno \(describe(code)); nothing sent")
            outcome.end = .noSocket(errno: code)
            return ([], outcome)
        }
        defer { close(fd) }
        if let interfaceName {
            // Gone (unplugged since the plan was made), or the system refused: skip it rather than ask unbound.
            var index = Int32(bitPattern: if_nametoindex(interfaceName))
            guard index != 0 else {
                let code = errno
                ScanLog.error("\(interfaceName): if_nametoindex failed, errno \(describe(code)): the interface is gone; nothing sent")
                outcome.end = .interfaceGone(interfaceName)
                return ([], outcome)
            }
            guard setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &index, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
                let code = errno
                ScanLog.error("\(interfaceName): setsockopt IP_BOUND_IF to index \(index) failed, errno \(describe(code)); nothing sent")
                outcome.end = .notBound(interfaceName, errno: code)
                return ([], outcome)
            }
            ScanLog.notice("\(interfaceName): socket held to interface index \(index) (IP_BOUND_IF)")
        }
        if fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) < 0 {
            let code = errno
            ScanLog.error("\(label): fcntl O_NONBLOCK failed, errno \(describe(code))")
        }
        ScanLog.notice("\(label): asking \(hosts.count) addresses (\(hosts.first ?? "none") to \(hosts.last ?? "none")) "
            + "on ports \(probes.map(\.port)), \(hosts.count * probes.count) queries")

        var found: [String: MixerIdentity] = [:]
        // Paced, about 2 ms an address: each query to a new address also makes the system look the address up (ARP),
        // and a burst of a thousand lookups is dropped on Wi-Fi, so a cold scan finds nothing (seen on the XR18).
        for host in hosts {
            for probe in probes {
                let failure = send(probe.request, to: host, port: probe.port, on: fd)
                if failure == 0 {
                    outcome.sent += 1
                } else {
                    if outcome.sendFailures[failure] == nil {
                        ScanLog.error("\(label): first send failure with errno \(describe(failure)), to \(host):\(probe.port)")
                    }
                    outcome.sendFailures[failure, default: 0] += 1
                }
            }
            if outcome.localPort == nil, outcome.sent > 0 {
                outcome.localPort = localPort(of: fd)
                ScanLog.notice("\(label): sending from local UDP port \(outcome.localPort.map { "\($0)" } ?? "unknown")")
            }
            let paced = ContinuousClock.now + .milliseconds(2)
            collect(on: fd, probes: probes, into: &found, outcome: &outcome, label: label) { ContinuousClock.now < paced }
        }
        sending = false
        listening.doneSending()
        ScanLog.notice("\(label): sent \(outcome.sent) of \(hosts.count * probes.count) queries; listening")
        collect(on: fd, probes: probes, into: &found, outcome: &outcome, label: label) { !listening.isOver }
        ScanLog.notice("\(label): done, listened to the end. Sent \(outcome.sent), send failures by errno \(describe(outcome.sendFailures)), "
            + "read failures by errno \(describe(outcome.readFailures)), \(outcome.datagrams) datagram(s) read, "
            + "\(outcome.identified) read as a Mixer, \(found.count) Mixer(s) found, local port \(outcome.localPort.map { "\($0)" } ?? "none")")
        let mixers = found
            .map { FoundMixer(host: $0.key, identity: $0.value) }
            .sorted { (ScanRange.parse($0.host) ?? 0) < (ScanRange.parse($1.host) ?? 0) }
        return (mixers, outcome)
    }

    /// Sends `query` to `host`; 0 when the system took it, else the errno.
    private static func send(_ query: [UInt8], to host: String, port: UInt16, on fd: Int32) -> Int32 {
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { return EINVAL }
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
            if sent >= 0 { return 0 }
            let code = errno
            guard code == EAGAIN else { return code }
            var writable = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard poll(&writable, 1, 50) > 0 else { return EAGAIN }
        }
    }

    /// Reads replies while `keepGoing`, keyed by the address they came from, and counts them in `outcome`. A reply is
    /// read by the probe for the port it came from, or by any probe that can read it.
    private static func collect(on fd: Int32, probes: [MixerProbe], into found: inout [String: MixerIdentity],
                                outcome: inout NetworkScanOutcome, label: String, while keepGoing: () -> Bool) {
        var buffer = [UInt8](repeating: 0, count: 2048)
        while keepGoing() {
            var from = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buffer, buffer.count, 0, $0, &length) }
            }
            guard count > 0 else {
                if count < 0 {
                    let code = errno
                    if code != EAGAIN, code != EWOULDBLOCK {
                        if outcome.readFailures[code] == nil { ScanLog.error("\(label): first read failure with errno \(describe(code))") }
                        outcome.readFailures[code, default: 0] += 1
                    }
                }
                usleep(2_000)
                continue
            }
            outcome.datagrams += 1
            let reply = Array(buffer[0..<count])
            let port = UInt16(bigEndian: from.sin_port)
            var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &from.sin_addr, &text, socklen_t(INET_ADDRSTRLEN))
            let sender = String(cString: text)
            let readers = probes.filter { $0.port == port } + probes.filter { $0.port != port }
            guard let identity = readers.lazy.compactMap({ $0.identity(reply) }).first else {
                ScanLog.notice("\(label): \(count) bytes from \(sender):\(port) that no probe reads as a Mixer")
                continue
            }
            outcome.identified += 1
            // The model only: a Mixer's name is never logged.
            ScanLog.notice("\(label): reply from \(sender):\(port), a \(identity.model)")
            found[sender] = identity
        }
    }

    /// The socket's own UDP port, once the system has given it one.
    private static func localPort(of fd: Int32) -> UInt16? {
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        return result == 0 ? UInt16(bigEndian: address.sin_port) : nil
    }

    /// "65 (No route to host)".
    private static func describe(_ code: Int32) -> String { "\(code) (\(String(cString: strerror(code))))" }

    /// "[65 (No route to host): 506]", or "none".
    private static func describe(_ counts: [Int32: Int]) -> String {
        counts.isEmpty ? "none" : "[" + counts.sorted { $0.key < $1.key }.map { "\(describe($0.key)): \($0.value)" }.joined(separator: ", ") + "]"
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
    static func firstSystemNetwork() -> ScanRange? {
        let facts = SystemNetworkInterfaces.addressFacts()
        let seen = facts.map { "\($0.name) \($0.address)/\($0.netmask) flags 0x\(String($0.flags.rawValue, radix: 16))" }
        guard let choice = firstNetworkChoice(from: facts) else {
            ScanLog.notice("one network: none chosen (en0, else the first other en interface, up and not loopback). IPv4 addresses: \(seen)")
            return nil
        }
        ScanLog.notice("one network: \(choice.name) \(choice.address), \(choice.range.hosts.count) addresses "
            + "(\(choice.range.hosts.first ?? "none") to \(choice.range.hosts.last ?? "none")), searched unbound. IPv4 addresses: \(seen)")
        return choice.range
    }
}
#endif
