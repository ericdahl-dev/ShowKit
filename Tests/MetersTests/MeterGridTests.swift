#if canImport(SwiftUI)
import Appearance
import MixerLink
import SwiftUI
import Testing
@testable import Meters

@MainActor
struct MeterGridTests {
    private static func vibes() -> Source {
        var source = Source(name: "vibes_16", color: .off)
        source.displayName = "vibes"
        return source
    }

    @Test("A lane shows the Source's display name, not the raw name with the icon number (ShowRecorder #1386)")
    func laneShowsDisplayName() {
        #expect(MeterGrid.shownName(of: Self.vibes()) == "vibes")
    }

    @Test("A Source the Mixer gave no name shows a dash")
    func unnamedLane() {
        #expect(MeterGrid.shownName(of: .fallback(usbChannel: 3)) == "–")
    }

    @Test("VoiceOver reads the display name too, on the level meter and on the lane's label")
    func voiceOverUsesDisplayName() {
        #expect(MeterGrid.levelLabel(index: 0, source: Self.vibes()) == "Level, USB Channel 1, vibes")
        #expect(MeterGrid.laneLabel(number: 1, source: Self.vibes()) == "USB Channel 1, vibes")
        #expect(MeterGrid.levelLabel(index: 0, source: nil) == "Level, USB Channel 1")
        #expect(MeterGrid.laneLabel(number: 1, source: nil) == "USB Channel 1")
    }

    @Test func meterFractionClampsToTheMinus60To0Scale() {
        #expect(MeterGrid.fraction(forDbfs: -90) == 0)
        #expect(MeterGrid.fraction(forDbfs: -60) == 0)
        #expect(MeterGrid.fraction(forDbfs: -30) == 0.5)
        #expect(MeterGrid.fraction(forDbfs: 0) == 1)
        #expect(MeterGrid.fraction(forDbfs: 6) == 1)
    }

    @Test("A name on a reversed Mixer color has at least 4.5:1 contrast on a light and a dark screen (#61)",
          arguments: MixerColor.Hue.allCases, [ColorScheme.light, .dark])
    func reversedNamesAreReadable(hue: MixerColor.Hue, scheme: ColorScheme) {
        let color = MixerColor(hue: hue, inverted: true)
        let screen = scheme == .light ? RGB(1, 1, 1) : RGB(0, 0, 0)
        let chip = shown(color.swiftUIColor, over: screen, in: scheme)
        let ratio = shown(color.chipText(on: scheme), over: chip, in: scheme).contrast(with: chip)
        #expect(ratio >= 4.5, "\(hue.name) on a \(scheme) screen: \(ratio):1")
    }

    /// What `color` looks like over `background`: the system's primary and secondary colors are partly see-through.
    private func shown(_ color: Color, over background: RGB, in scheme: ColorScheme) -> RGB {
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        let c = color.resolve(in: environment)
        func mix(_ top: Float, _ bottom: Double) -> Double { Double(top * c.opacity) + bottom * Double(1 - c.opacity) }
        return RGB(mix(c.red, background.red), mix(c.green, background.green), mix(c.blue, background.blue))
    }
}
#endif
