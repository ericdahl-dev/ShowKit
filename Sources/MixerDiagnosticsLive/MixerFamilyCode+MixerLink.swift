#if canImport(Network)
import MixerDiagnostics
import MixerLink

extension MixerFamilyCode {
    /// The report's code for one of MixerLink's families. The switch is exhaustive on purpose: a family MixerLink adds
    /// fails to build here until it is mapped, to a code of its own or to `.other`.
    public init(_ family: MixerFamily) {
        switch family {
        case .xAir: self = .xAir
        case .x32: self = .x32
        case .wing: self = .wing
        }
    }

    /// The family an audio interface's name points to, as MixerLink reads it, among the families Mixer Check offers:
    /// the X Air and the X32. Never the WING, whatever MixerLink's `offersWing` says, so Mixer Check never asks a WING
    /// anything. Nil for an ordinary interface.
    public init?(audioInterfaceName name: String) {
        guard let family = MixerFamily(audioInterfaceName: name, offering: MixerFamily.offered(wing: false)) else { return nil }
        self.init(family)
    }
}
#endif
