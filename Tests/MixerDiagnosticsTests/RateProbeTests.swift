import Foundation
import Testing

@testable import MixerDiagnostics

/// The sample-rate check (#71): which of 44.1, 48, 88.2 and 96 kHz the interface takes, and the original rate always
/// put back, after a rate that throws and after a cancel too.
@Suite("Rate probe")
struct RateProbeTests {
    static let rates: [Double] = [44_100, 48_000, 88_200, 96_000]

    static func route(rate: Double, name: String = "X18/XR18", advertised: [Double]? = nil) -> USBAudioFacts {
        USBAudioFacts(name: name, isUSB: true, portType: "USBAudio", inputChannels: 18, maximumInputChannels: 18,
                      outputChannels: 18, sampleRate: rate, advertisedRates: advertised, mixerFamily: MixerFamilyCode(usbDeviceName: name))
    }

    @Test("An interface that offers every rate accepts each one, and the original comes back", arguments: rates)
    func everyRateOffered(original: Double) async throws {
        let fake = FakeAudioRoute(route: Self.route(rate: original), offeredRates: Self.rates)
        let result = try await RateProbe.run(fake)
        #expect(result.originalRate == original)
        #expect(result.results.map(\.sampleRate) == Self.rates)
        #expect(result.results.allSatisfy { $0.outcome == .accepted })
        #expect(result.results.map(\.actualRate) == Self.rates)
        #expect(result.restored && !result.canceled)
        #expect(fake.restores == [original])
        #expect(fake.currentRate == original)
    }

    @Test("An XR18 stays at 48 kHz: the other rates aren't offered, though nothing threw")
    func fixedRate() async throws {
        let fake = FakeAudioRoute(route: Self.route(rate: 48_000), offeredRates: [48_000])
        let result = try await RateProbe.run(fake)
        #expect(result.results.map(\.outcome) == [.notOffered, .accepted, .notOffered, .notOffered])
        #expect(result.results.map(\.actualRate) == [48_000, 48_000, 48_000, 48_000])
        #expect(fake.trials == Self.rates)
        #expect(result.restored)
    }

    @Test("A rate the device doesn't advertise is not offered and never tried", arguments: rates)
    func advertisedRatesSkipTrials(original: Double) async throws {
        let advertised: [Double] = [44_100, 48_000, 96_000]
        let fake = FakeAudioRoute(route: Self.route(rate: original, advertised: advertised), offeredRates: Self.rates)
        let result = try await RateProbe.run(fake)
        #expect(result.results.map(\.outcome) == [.accepted, .accepted, .notOffered, .accepted])
        #expect(result.results[2].actualRate == nil)
        #expect(fake.trials == advertised)
        #expect(result.restored)
    }

    @Test("A rate that throws is failed with its reason; the others go on, and the original is restored", arguments: rates)
    func restoreAfterThrow(throwing: Double) async throws {
        let fake = FakeAudioRoute(route: Self.route(rate: 48_000), offeredRates: Self.rates, failingRates: [throwing: .rateRejected])
        let result = try await RateProbe.run(fake)
        let failed = try #require(result.results.first { $0.sampleRate == throwing })
        #expect(failed.outcome == .failed && failed.reason == "rateRejected" && failed.actualRate == nil)
        #expect(result.results.filter { $0.outcome == .accepted }.count == 3)
        #expect(result.restored)
        #expect(fake.currentRate == 48_000)
    }

    @Test("A canceled run tries no more rates, and still restores the original", arguments: rates)
    func restoreAfterCancel(cancelAt: Double) async throws {
        let fake = FakeAudioRoute(route: Self.route(rate: 44_100), offeredRates: Self.rates)
        // Cancels the run's own task in the middle of the trial for `cancelAt`, as a person tapping Stop would.
        fake.onTrial = { rate in
            if rate == cancelAt { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let result = try await Task { try await RateProbe.run(fake) }.value
        let tried = Self.rates.prefix { $0 != cancelAt } + [cancelAt]
        #expect(fake.trials == Array(tried))
        #expect(result.results.map(\.sampleRate) == Array(tried))
        #expect(result.canceled == (cancelAt != Self.rates.last))
        #expect(fake.restores == [44_100])
        #expect(result.restored)
        #expect(fake.currentRate == 44_100)
    }

    @Test("The fake, like a real session call, skips a restore asked for from a canceled task")
    func fakeSkipsCanceledRestore() async {
        let fake = FakeAudioRoute(route: Self.route(rate: 44_100), offeredRates: Self.rates)
        await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await fake.restore(sampleRate: 48_000)
        }.value
        #expect(fake.restores.isEmpty)
    }

    @Test("A restore that doesn't take is reported as not restored")
    func restoreFails() async throws {
        let fake = FakeAudioRoute(route: Self.route(rate: 44_100), offeredRates: Self.rates, restoreWorks: false)
        let result = try await RateProbe.run(fake)
        #expect(!result.restored)
        #expect(fake.currentRate == 96_000)
    }

    @Test("No route: nothing is tried or restored")
    func noRoute() async {
        let fake = FakeAudioRoute(route: nil)
        await #expect(throws: RouteProblem.noRoute) { try await RateProbe.run(fake) }
        #expect(fake.trials.isEmpty && fake.restores.isEmpty)
    }

    @Test("A route that can't be read: its problem, and nothing changed")
    func unreadableRoute() async {
        let fake = FakeAudioRoute(route: Self.route(rate: 48_000), routeProblem: .microphoneDenied)
        await #expect(throws: RouteProblem.microphoneDenied) { try await RateProbe.run(fake) }
        #expect(fake.trials.isEmpty && fake.restores.isEmpty)
    }

    @Test("A route that doesn't try rates (the Mac, unless the person opts in) changes nothing: every rate it lists is not tried",
          arguments: rates)
    func ratesNotTried(original: Double) async throws {
        let fake = FakeAudioRoute(route: Self.route(rate: original, advertised: [44_100, 48_000]), offeredRates: Self.rates,
                                  triesRates: false)
        #expect(!fake.triesRates)
        let result = try await RateProbe.run(fake)
        #expect(fake.trials.isEmpty, "no rate is asked for")
        #expect(fake.restores.isEmpty, "nothing changed, so nothing is restored")
        #expect(fake.currentRate == original)
        #expect(result.results.map(\.sampleRate) == Self.rates)
        #expect(result.results.map(\.outcome) == [.notTried, .notTried, .notOffered, .notOffered])
        #expect(result.results.allSatisfy { $0.actualRate == nil && $0.reason == nil })
        #expect(result.originalRate == original && result.restored && !result.canceled)
    }

    @Test("A route tries rates unless it says otherwise")
    func triesRatesByDefault() {
        struct Plain: AudioRouteProbe {
            func route() async throws(RouteProblem) -> USBAudioFacts? { nil }
            func trial(sampleRate: Double) async throws(RouteProblem) -> RateTrial { RateTrial(requested: sampleRate, actual: sampleRate) }
            func restore(sampleRate: Double) async {}
        }
        #expect(Plain().triesRates)
        #expect(FakeAudioRoute(route: nil).triesRates)
    }

    @Test("Core Audio's offered rates, in whole hertz, become the advertised rates; an empty list is unknown, not none")
    func advertisedRates() {
        #expect(USBAudioFacts.advertisedRates(wholeHertz: [44_100, 48_000, 96_000]) == [44_100, 48_000, 96_000])
        #expect(USBAudioFacts.advertisedRates(wholeHertz: [96_000, 48_000, 48_000]) == [48_000, 96_000])
        #expect(USBAudioFacts.advertisedRates(wholeHertz: [48_000]) == [48_000])
        #expect(USBAudioFacts.advertisedRates(wholeHertz: []) == nil)
        #expect(USBAudioFacts.advertisedRates(wholeHertz: [0, -1]) == nil)
    }

    @Test("The result round-trips through JSON with stable outcome names")
    func resultRoundTrips() throws {
        #expect(RateOutcome.allCases.map(\.rawValue) == ["accepted", "notOffered", "failed", "notTried"])
        let result = RateProbeResult(originalRate: 48_000, results: [
            RateResult(sampleRate: 44_100, outcome: .notOffered, actualRate: 48_000),
            RateResult(sampleRate: 88_200, outcome: .failed, reason: RouteProblem.rateRejected.rawValue),
        ], restored: true)
        #expect(try JSONDecoder().decode(RateProbeResult.self, from: JSONEncoder().encode(result)) == result)
    }
}

/// The USB device facts (#71): the Mixer family guessed from the interface's name.
@Suite("USB audio facts")
struct USBAudioFactsTests {
    @Test("Names point to a Mixer family", arguments: [
        ("X18/XR18", MixerFamilyCode.xAir), ("MR18", .xAir), ("X-USB", .x32), ("X-LIVE", .x32), ("DN32-USB", .x32),
        ("M32", .x32), ("WING", .wing),
    ])
    func family(name: String, family: MixerFamilyCode) {
        #expect(MixerFamilyCode(usbDeviceName: name) == family)
    }

    @Test("An ordinary interface's name points to none", arguments: ["Scarlett 18i20 USB", "MacBook Pro Microphone", ""])
    func noFamily(name: String) {
        #expect(MixerFamilyCode(usbDeviceName: name) == nil)
    }

    @Test("Family and problem codes are stable")
    func codes() {
        #expect(MixerFamilyCode.allCases.map(\.rawValue) == ["xAir", "x32", "wing", "other"])
        #expect(RouteProblem.allCases.map(\.rawValue) == [
            "noRoute", "microphoneDenied", "sessionFailed", "rateRejected", "routeChanged", "other",
        ])
    }

    @Test("Facts round-trip through JSON")
    func roundTrip() throws {
        let facts = RateProbeTests.route(rate: 48_000, advertised: [44_100, 48_000])
        #expect(try JSONDecoder().decode(USBAudioFacts.self, from: JSONEncoder().encode(facts)) == facts)
    }
}
