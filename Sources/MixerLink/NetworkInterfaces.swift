// Pure: no Apple framework, so it builds and tests on Linux too (#92). The system's interface list comes from
// `SystemNetworkInterfaces`, Apple-only.

/// The addresses Find mixers asks (#289): every host on the device's own IPv4 network, except the device, and at
/// most a /22.
public struct ScanRange: Equatable, Sendable {
    public let hosts: [String]

    /// - Parameters:
    ///   - address: the device's own IPv4 address, such as "192.168.1.23".
    ///   - netmask: its network's mask, such as "255.255.255.0".
    public init?(address: String, netmask: String) {
        guard let own = Self.parse(address), let netmask = Self.parse(netmask) else { return nil }
        // A network bigger than a /22 is scanned only in the /22 around the device, to keep it to a few seconds.
        let mask = netmask | Self.widestScanMask
        let network = own & mask
        let broadcast = network | ~mask
        guard broadcast > network + 1 else { return nil }
        hosts = ((network + 1)..<broadcast).filter { $0 != own }.map(Self.format)
    }

    /// Exactly `hosts`, for a test that asks chosen addresses on a chosen interface.
    init(hosts: [String]) {
        self.hosts = hosts
    }

    /// A /22: at most 1,022 addresses.
    static let widestScanMask: UInt32 = 0xFFFF_FC00

    static func parse(_ text: String) -> UInt32? {
        let parts = text.split(separator: ".").compactMap { UInt8($0) }
        guard parts.count == 4 else { return nil }
        return parts.reduce(0) { $0 << 8 | UInt32($1) }
    }

    static func format(_ value: UInt32) -> String {
        (0..<4).reversed().map { String(value >> ($0 * 8) & 0xFF) }.joined(separator: ".")
    }
}

/// One network the device is on, as Find Mixers searches it (#92): an interface with its IPv4 address and the label
/// the operator reads.
public struct NetworkInterface: Equatable, Hashable, Sendable {
    public enum Kind: Equatable, Hashable, Sendable {
        case wifi, wiredEthernet, other
    }

    /// The BSD name, such as "en0". It can change between plug-ins, so it is never saved.
    public var name: String
    public var kind: Kind
    /// The device's own IPv4 address on it, such as "192.168.1.23".
    public var address: String
    public var netmask: String
    /// "Wi-Fi", "USB Ethernet" (iPhone and iPad), "Ethernet" (Mac) or "Other network".
    public var label: String

    public init(name: String, kind: Kind, address: String, netmask: String, label: String) {
        self.name = name
        self.kind = kind
        self.address = address
        self.netmask = netmask
        self.label = label
    }

    /// A self-assigned 169.254/16 address: no DHCP on that network, so it is never scanned (#92).
    public var isLinkLocal: Bool { InterfaceFact.isLinkLocal(address) }

    /// What Find Mixers shows for a network with only a self-assigned address (#92), such as "USB Ethernet has no
    /// address, so Find Mixers can't search it. Connect the Mixer and this device to a router." An "Other network" is
    /// "This network" here.
    public var noUsableAddressNote: String {
        "\(kind == .other ? "This network" : label) has no address, so Find Mixers can't search it. Connect the Mixer and this device to a router."
    }
}

/// What the system reports about one IPv4 address of one interface (#92). The planner decides what counts; tests pass
/// these in directly, so no test depends on the machine's own interfaces.
public struct InterfaceFact: Equatable, Sendable {
    /// The interface's flags: the `IFF_*` bits from `getifaddrs`, which have the same values on Apple's systems and
    /// Linux.
    public struct Flags: OptionSet, Equatable, Sendable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }

        public static let up = Flags(rawValue: 0x1)            // IFF_UP
        public static let loopback = Flags(rawValue: 0x8)      // IFF_LOOPBACK
        public static let pointToPoint = Flags(rawValue: 0x10) // IFF_POINTOPOINT
        public static let running = Flags(rawValue: 0x40)      // IFF_RUNNING
    }

    /// The interface's type as NWPathMonitor names it (`NWInterface.InterfaceType`).
    public enum PathType: Equatable, Sendable {
        case wifi, wiredEthernet, cellular, loopback, other
    }

    public var name: String
    public var address: String
    public var netmask: String
    public var flags: Flags
    /// Nil when NWPathMonitor didn't list the interface (or didn't answer in time).
    public var pathType: PathType?

    public init(name: String, address: String, netmask: String, flags: Flags, pathType: PathType?) {
        self.name = name
        self.address = address
        self.netmask = netmask
        self.flags = flags
        self.pathType = pathType
    }

    static func isLinkLocal(_ address: String) -> Bool {
        guard let value = ScanRange.parse(address) else { return false }
        return value & 0xFFFF_0000 == 0xA9FE_0000  // 169.254.0.0/16
    }
}

/// Where the system's interface list comes from: `SystemNetworkInterfaces` on Apple's systems, a fake in tests.
public protocol NetworkInterfaceProvider: Sendable {
    func interfaceFacts() async -> [InterfaceFact]
}

/// One network to search, and the addresses on it.
public struct ScanNetwork: Equatable, Sendable {
    public let interface: NetworkInterface
    public let range: ScanRange

    public init(interface: NetworkInterface, range: ScanRange) {
        self.interface = interface
        self.range = range
    }
}

/// Every network Find Mixers searches, and the ones it can't (#92).
public struct ScanPlan: Equatable, Sendable {
    /// The networks to search, wired first, then Wi-Fi, then any other: the order results are listed in.
    public var networks: [ScanNetwork]
    /// Networks with only a self-assigned 169.254 address: reported with `noUsableAddressNote`, never scanned.
    public var linkLocalOnly: [NetworkInterface]
    /// Networks left out to keep the search to a few seconds (more than `maxInterfaces`, or `maxHosts` addresses).
    public var overBudget: [NetworkInterface]

    public init(networks: [ScanNetwork] = [], linkLocalOnly: [NetworkInterface] = [], overBudget: [NetworkInterface] = []) {
        self.networks = networks
        self.linkLocalOnly = linkLocalOnly
        self.overBudget = overBudget
    }

    /// The plan for `facts`.
    ///
    /// - An interface counts when it is up and running, not loopback or point-to-point (VPNs, cellular), and
    ///   NWPathMonitor calls it Wi-Fi or wired Ethernet. One NWPathMonitor doesn't list is kept as "Other network" when
    ///   its name starts with "en"; anything else unlisted (a bridge, a VM's network) is left out.
    /// - An interface with only a 169.254 address is reported, not scanned. One with a usable address too is scanned
    ///   on its first usable address.
    /// - At most `maxInterfaces` networks and `maxHosts` addresses, kept in order: wired, Wi-Fi, other.
    ///
    /// - Parameter isIOS: labels wired Ethernet "USB Ethernet" (an iPhone or iPad has no built-in Ethernet) rather
    ///   than "Ethernet".
    public static func make(from facts: [InterfaceFact], isIOS: Bool, maxInterfaces: Int = 4, maxHosts: Int = 2_048) -> ScanPlan {
        let explained = explain(facts, isIOS: isIOS, maxInterfaces: maxInterfaces, maxHosts: maxHosts)
        for (fact, decision) in zip(facts, explained.decisions) {
            ScanLog.notice("plan: \(fact.name) \(fact.address)/\(fact.netmask), path type \(fact.pathType.map { "\($0)" } ?? "not listed"), "
                + "flags 0x\(String(fact.flags.rawValue, radix: 16)): \(decision.logText)")
        }
        let plan = explained.plan
        ScanLog.notice("plan: \(plan.networks.count) network(s) to search: "
            + "[\(plan.networks.map { "\($0.interface.name) \($0.interface.label) \($0.interface.address), \($0.range.hosts.count) addresses" }.joined(separator: "; "))]"
            + "; link-local only: \(plan.linkLocalOnly.map(\.name)); over budget: \(plan.overBudget.map(\.name))")
        return plan
    }

    /// Why `make` searched or left out one `InterfaceFact` (#1471): logged in Debug builds, so a search that finds
    /// nothing shows which networks it chose and why.
    enum Decision: Equatable, Sendable {
        /// Searched on this address.
        case searched
        /// Only a self-assigned 169.254 address: reported with `noUsableAddressNote`.
        case linkLocalOnly
        /// Left out to keep the search to a few seconds.
        case overBudget
        /// Not both up and running (an adapter with its cable out).
        case notUpAndRunning
        case loopback
        /// A VPN or cellular link.
        case pointToPoint
        /// NWPathMonitor called it neither Wi-Fi nor wired Ethernet.
        case notWiFiOrEthernet(InterfaceFact.PathType)
        /// NWPathMonitor didn't list it, and its name doesn't start with "en" (a bridge, a VM's network).
        case unlistedNotEn
        /// Its address and mask make no range to search (a /31 or /32).
        case noRange
        /// Another address of an interface already searched or reported.
        case otherAddressOfSameInterface

        var logText: String {
            switch self {
            case .searched: "searched"
            case .linkLocalOnly: "left out: only a self-assigned 169.254 address"
            case .overBudget: "left out: over the budget (networks or addresses)"
            case .notUpAndRunning: "left out: not up and running"
            case .loopback: "left out: loopback"
            case .pointToPoint: "left out: point-to-point (VPN or cellular)"
            case .notWiFiOrEthernet(let type): "left out: NWPathMonitor calls it \(type), not Wi-Fi or wired Ethernet"
            case .unlistedNotEn: "left out: NWPathMonitor didn't list it and its name doesn't start with en"
            case .noRange: "left out: its address and mask make no range to search"
            case .otherAddressOfSameInterface: "not used: another address of the same interface is used"
            }
        }
    }

    /// The plan for `facts`, as `make` makes it, and why each fact was searched or left out, in the facts' order.
    static func explain(_ facts: [InterfaceFact], isIOS: Bool, maxInterfaces: Int = 4,
                        maxHosts: Int = 2_048) -> (plan: ScanPlan, decisions: [Decision]) {
        // Every fact gets its decision below; one left unset would be a bug, logged as "no range".
        var decisions = [Decision?](repeating: nil, count: facts.count)
        var usable: [(fact: Int, interface: NetworkInterface, range: ScanRange)] = []
        var linkLocal: [(fact: Int, interface: NetworkInterface)] = []
        for (index, fact) in facts.enumerated() {
            guard fact.flags.contains([.up, .running]) else { decisions[index] = .notUpAndRunning; continue }
            guard !fact.flags.contains(.loopback) else { decisions[index] = .loopback; continue }
            guard !fact.flags.contains(.pointToPoint) else { decisions[index] = .pointToPoint; continue }
            guard let kind = kind(of: fact) else {
                decisions[index] = fact.pathType.map(Decision.notWiFiOrEthernet) ?? .unlistedNotEn
                continue
            }
            let interface = NetworkInterface(name: fact.name, kind: kind, address: fact.address, netmask: fact.netmask,
                                             label: label(of: kind, isIOS: isIOS))
            if interface.isLinkLocal {
                if linkLocal.contains(where: { $0.interface.name == fact.name }) {
                    decisions[index] = .otherAddressOfSameInterface
                } else {
                    linkLocal.append((index, interface))
                }
            } else if usable.contains(where: { $0.interface.name == fact.name }) {
                decisions[index] = .otherAddressOfSameInterface
            } else if let range = ScanRange(address: fact.address, netmask: fact.netmask) {
                usable.append((index, interface, range))
            } else {
                decisions[index] = .noRange
            }
        }
        // An interface with a usable address is searched there; its 169.254 address needs no note.
        var linkLocalOnly: [NetworkInterface] = []
        for link in linkLocal {
            if usable.contains(where: { $0.interface.name == link.interface.name }) {
                decisions[link.fact] = .otherAddressOfSameInterface
            } else {
                decisions[link.fact] = .linkLocalOnly
                linkLocalOnly.append(link.interface)
            }
        }

        var plan = ScanPlan(linkLocalOnly: linkLocalOnly)
        var hosts = 0
        for kind in [NetworkInterface.Kind.wiredEthernet, .wifi, .other] {
            // Wired first (the reason for #92), then Wi-Fi, then other; the system's order within each.
            for candidate in usable where candidate.interface.kind == kind {
                if plan.networks.count < maxInterfaces, hosts + candidate.range.hosts.count <= maxHosts {
                    plan.networks.append(ScanNetwork(interface: candidate.interface, range: candidate.range))
                    hosts += candidate.range.hosts.count
                    decisions[candidate.fact] = .searched
                } else {
                    plan.overBudget.append(candidate.interface)
                    decisions[candidate.fact] = .overBudget
                }
            }
        }
        return (plan, decisions.map { $0 ?? .noRange })
    }

    /// The network Find Mixers makes of the interface with the device's own `address`, with the same kind and label
    /// (#118). Nil when Find Mixers leaves the interface out (a VPN, cellular), or when two interfaces have that address.
    static func network(at address: String, in facts: [InterfaceFact], isIOS: Bool) -> NetworkInterface? {
        let plan = explain(facts.filter { $0.address == address }, isIOS: isIOS).plan
        let found = plan.networks.map(\.interface) + plan.linkLocalOnly
        return found.count == 1 ? found[0] : nil
    }

    private static func kind(of fact: InterfaceFact) -> NetworkInterface.Kind? {
        switch fact.pathType {
        case .wifi: .wifi
        case .wiredEthernet: .wiredEthernet
        case .cellular, .loopback, .other: nil
        // Not listed: an "en" interface may still be Wi-Fi or Ethernet (one with only a 169.254 address, say).
        case nil: fact.name.hasPrefix("en") ? .other : nil
        }
    }

    private static func label(of kind: NetworkInterface.Kind, isIOS: Bool) -> String {
        switch kind {
        case .wifi: "Wi-Fi"
        case .wiredEthernet: isIOS ? "USB Ethernet" : "Ethernet"
        case .other: "Other network"
        }
    }
}

/// The interface the single-network rule chose (#1471), for the Debug log.
struct FirstNetworkChoice: Equatable, Sendable {
    let name: String
    let address: String
    let range: ScanRange
}

extension ScanRange {
    /// The single network Find Mixers searched before #92, kept for the deprecated `currentNetwork()`: en0 if it's up
    /// and not loopback, else the first other "en" interface. Nil with no such network.
    static func firstNetwork(from facts: [InterfaceFact]) -> ScanRange? { firstNetworkChoice(from: facts)?.range }

    /// `firstNetwork(from:)`, with the interface and address it chose.
    static func firstNetworkChoice(from facts: [InterfaceFact]) -> FirstNetworkChoice? {
        let candidates = facts.compactMap { fact -> FirstNetworkChoice? in
            guard fact.flags.contains(.up), !fact.flags.contains(.loopback),
                  let range = ScanRange(address: fact.address, netmask: fact.netmask) else { return nil }
            return FirstNetworkChoice(name: fact.name, address: fact.address, range: range)
        }
        // en0 is Wi-Fi on an iPhone and usually the built-in network on a Mac; other "en" interfaces are Ethernet.
        return candidates.first { $0.name == "en0" } ?? candidates.first { $0.name.hasPrefix("en") }
    }
}
