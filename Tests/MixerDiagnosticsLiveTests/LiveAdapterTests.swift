#if os(macOS)
import CoreAudioIO
import MixerDiagnostics
import MixerLink
import Testing

@testable import MixerDiagnosticsLive

/// Smoke tests of the Apple adapters (#71) on the Mac. A CI runner is a virtual Mac, usually with no audio interface, so
/// these check that the adapters run and never change anything; only a real device with a Mixer checks them for real.
/// The probes here skip the microphone permission (`granted`): an unbundled test process on a runner can't answer the
/// prompt. The permission decision itself is tested in MixerDiagnosticsTests (`MicrophonePermissionTests`).
@Suite("Mixer diagnostics: live adapters on the Mac")
struct LiveAdapterTests {
    static func probe(triesRates: Bool = false) -> CoreAudioRouteProbe {
        CoreAudioRouteProbe(triesRates: triesRates) { () async throws(RouteProblem) in }
    }

    @Test("The live device facts name a Mac, its model and its OS")
    func deviceFacts() {
        let facts = LiveDeviceFacts().deviceFacts()
        #expect(!facts.modelIdentifier.isEmpty)
        #expect(facts.platform == .mac)
        #expect(!facts.osVersion.isEmpty)
        #expect(facts.osVersion.split(separator: ".").allSatisfy { Int($0) != nil })
    }

    @Test("Reading the route on a Mac with or without an interface returns facts or nil, and never crashes")
    func route() async {
        let probe = Self.probe()
        do {
            if let facts = try await probe.route() {
                #expect(!facts.name.isEmpty)
                #expect(facts.inputChannels > 0)
                #expect(facts.sampleRate >= 0)
                #expect(facts.advertisedRates.map { !$0.isEmpty } ?? true)
            }
        } catch {
            // A route problem is an answer too; reaching here without a crash is the test.
        }
    }

    @Test("The Mac probe doesn't try rates unless asked, so the rate check leaves the interface as it was")
    func ratesNotTriedByDefault() async throws {
        let probe = Self.probe()
        #expect(!probe.triesRates)
        #expect(CoreAudioRouteProbe(triesRates: true).triesRates)
        guard let before = try? await probe.route() else { return }
        let result = try await RateProbe.run(probe)
        #expect(result.results.allSatisfy { $0.outcome == .notTried || $0.outcome == .notOffered })
        #expect(result.originalRate == before.sampleRate)
        #expect(try await probe.route()?.sampleRate == before.sampleRate)
    }

    @Test("Without opting in, a trial asked for anyway changes nothing and says why")
    func trialWithoutOptingIn() async {
        await #expect(throws: RouteProblem.self) { try await CoreAudioRouteProbe().trial(sampleRate: 96_000) }
    }

    @Test("MixerLink's families map to the report's codes")
    func familyCodes() {
        #expect(MixerFamilyCode(MixerFamily.xAir) == .xAir)
        #expect(MixerFamilyCode(MixerFamily.x32) == .x32)
        #expect(MixerFamilyCode(MixerFamily.wing) == .wing)
    }

    @Test("An interface's name points to its family, and never to the WING, even with the WING turned on in MixerLink")
    func familyFromName() {
        let cases: [(String, MixerFamilyCode?)] = [
            ("X18/XR18", .xAir), ("MR18", .xAir), ("X-USB", .x32), ("DN32-LIVE", .x32),
            ("WING", nil), ("Scarlett 18i20 USB", nil), ("", nil),
        ]
        let wasOffered = MixerFamily.offersWing
        defer { MixerFamily.offersWing = wasOffered }
        for offersWing in [false, true] {
            MixerFamily.offersWing = offersWing
            for (name, code) in cases {
                #expect(MixerFamilyCode(audioInterfaceName: name) == code, "\(name), WING offered: \(offersWing)")
            }
        }
    }

    @Test("Host ticks per second come from the Mach timebase")
    func hostTicks() {
        let ticks = LiveAudioDevices.hostTicksPerSecond
        #expect(ticks > 0 && ticks.isFinite)
    }
}
#endif
