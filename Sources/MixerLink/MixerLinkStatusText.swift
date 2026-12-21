#if canImport(Network)
import Foundation

extension MixerLinkStatus {
    /// What Settings › Mixer Link says about the Link. Not connected, it names the Mixers the Link works with, from
    /// `families` (the families offered in this run of the app, so the WING only where it is turned on). Up, it says
    /// what kind of Mixer the Link is on, from the model the Mixer gave: the same reading that picked its driver. Down,
    /// it says what `describing` words the problem as: each app words its own (#41).
    public func settingsText(offering families: [MixerFamily] = MixerFamily.allCases,
                             describing: (MixerLinkProblem) -> String) -> String {
        switch self {
        case .idle:
            "Not connected. Works with \(Self.list(families.map(\.linkModels))). Stems use USB Channel names."
        case .connecting(let host):
            "Connecting to \(host)…"
        case .up(let identity, let path):
            Self.connectedText(identity, path: path)
        case .down(let problem):
            describing(problem)
        }
    }

    /// "Connected to a WING · FOH (WING Rack) · USB Ethernet", with the network the Link is held to as Find Mixers
    /// labels it, or without one when it names none (#104). A WING's model shows by its plain name; the code it
    /// reports stays in `identity.model`.
    private static func connectedText(_ identity: MixerIdentity, path: MixerLinkPath) -> String {
        let family = MixerFamily.reading(model: identity.model)
        var shown = identity
        if family == .wing { shown.model = wingModelName(identity.model) }
        let parts = ["Connected to \(family.linkKind)", shown.nameAndModel] + (path.networkLabel.map { [$0] } ?? [])
        return parts.joined(separator: " · ")
    }

    /// A WING's plain model name from the code it reports: "wing-rack" is "WING Rack"; "ngc-full" and any other code
    /// read as "WING".
    private static func wingModelName(_ code: String) -> String {
        switch code.lowercased() {
        case "wing-rack": "WING Rack"
        case "wing-compact": "WING Compact"
        default: "WING"
        }
    }

    /// "A", "A and B", "A, B and C".
    private static func list(_ items: [String]) -> String {
        guard let last = items.last else { return "" }
        let rest = items.dropLast()
        return rest.isEmpty ? last : "\(rest.joined(separator: ", ")) and \(last)"
    }
}

extension MixerFamily {
    /// The family and its models as the Mixer Link status names them: "X Air (XR12/16/18, MR18)".
    fileprivate var linkModels: String {
        switch self {
        case .xAir: "X Air (XR12/16/18, MR18)"
        case .x32: "X32/M32"
        case .wing: "WING"
        }
    }

    /// The family with its article, for "Connected to an X Air".
    fileprivate var linkKind: String {
        switch self {
        case .xAir: "an X Air"
        case .x32: "an X32"
        case .wing: "a WING"
        }
    }
}
#endif
