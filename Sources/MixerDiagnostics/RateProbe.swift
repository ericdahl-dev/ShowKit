// The sample-rate check (#71): asks the interface for each common rate in turn and notes which it takes, then puts the
// original rate back. Changing the rate is a real change to the person's setup (on the Mac it changes the interface's
// rate for every app), so the original is always restored, even when a trial throws or the check is canceled.

/// The audio route, as the USB checks see it. Live on a device (the Apple module), `FakeAudioRoute` in tests and
/// previews.
public protocol AudioRouteProbe: Sendable {
    /// The current route; nil when there is none.
    func route() async throws(RouteProblem) -> USBAudioFacts?
    /// Asks the route for `sampleRate` and says what it runs at afterwards.
    func trial(sampleRate: Double) async throws(RouteProblem) -> RateTrial
    /// Puts the route back to `sampleRate`, as well as it can. Never throws: the probe reads the route back to see
    /// whether it worked.
    func restore(sampleRate: Double) async
    /// Whether the rate check may try rates on this route. False where trying one is a change the person hasn't agreed
    /// to (on the Mac a rate trial changes the interface's rate for every app, so it is opt-in): the check then tries
    /// and restores nothing, and notes each rate as not tried. True unless a route says otherwise.
    var triesRates: Bool { get }
}

extension AudioRouteProbe {
    public var triesRates: Bool { true }
}

/// One rate asked for, and the rate the route ran at afterwards. A route that stays where it was (an XR18 only runs at
/// 48 kHz) doesn't offer the rate asked for, even though nothing threw.
public struct RateTrial: Sendable, Equatable, Codable {
    public var requested: Double
    public var actual: Double

    public init(requested: Double, actual: Double) {
        self.requested = requested
        self.actual = actual
    }
}

/// How one rate came out.
public enum RateOutcome: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    /// The route ran at the rate.
    case accepted
    /// The route stayed at another rate, or doesn't list this one.
    case notOffered
    /// Asking for the rate threw; `RateResult.reason` says why.
    case failed
    /// Not asked for: the route doesn't try rates (`AudioRouteProbe.triesRates`), so nothing was changed. Says nothing
    /// about whether the route takes the rate.
    case notTried
}

/// One rate's result.
public struct RateResult: Sendable, Equatable, Codable {
    public var sampleRate: Double
    public var outcome: RateOutcome
    /// The route's rate after the trial; nil when it wasn't tried (not advertised) or it threw.
    public var actualRate: Double?
    /// A `RouteProblem` raw value when the outcome is failed.
    public var reason: String?

    public init(sampleRate: Double, outcome: RateOutcome, actualRate: Double? = nil, reason: String? = nil) {
        self.sampleRate = sampleRate
        self.outcome = outcome
        self.actualRate = actualRate
        self.reason = reason
    }
}

/// The whole rate check: each rate's result and whether the original rate was put back.
public struct RateProbeResult: Sendable, Equatable, Codable {
    /// The route's rate before the check.
    public var originalRate: Double
    /// One result per rate tried, in the order asked. A canceled check holds only the rates tried before the cancel.
    public var results: [RateResult]
    /// Whether the route read back at `originalRate` after the restore.
    public var restored: Bool
    /// Whether the check was canceled before every rate was tried.
    public var canceled: Bool

    public init(originalRate: Double, results: [RateResult], restored: Bool, canceled: Bool = false) {
        self.originalRate = originalRate
        self.results = results
        self.restored = restored
        self.canceled = canceled
    }
}

/// Runs the sample-rate check.
public enum RateProbe {
    /// The rates Mixer Check asks for: the four a Take is recorded at.
    public static let standardRates: [Double] = [44_100, 48_000, 88_200, 96_000]

    /// Tries each of `rates` on `probe`'s route, then restores the original rate and reads it back.
    ///
    /// A rate the route advertises leaving out is noted as not offered without being tried. A trial that throws is
    /// noted as failed, and the next rate is tried. On cancel no further rate is tried. The restore runs in an
    /// unstructured task that the run awaits, so it isn't canceled with the run and always happens.
    ///
    /// A route that doesn't try rates (`triesRates` false) is never asked for a rate or restored: each rate it lists is
    /// noted as not tried, and `restored` says whether it still reads at the original rate.
    /// Throws `noRoute` when there is no route to try, and whatever reading the route throws; nothing is changed then.
    public static func run(_ probe: any AudioRouteProbe, rates: [Double] = standardRates) async throws(RouteProblem) -> RateProbeResult {
        guard let route = try await probe.route() else { throw .noRoute }
        let original = route.sampleRate
        guard probe.triesRates else {
            let results = rates.map { rate in
                RateResult(sampleRate: rate, outcome: route.advertisedRates.map { $0.contains(rate) } ?? true ? .notTried : .notOffered)
            }
            let unchanged = (try? await probe.route())?.sampleRate == original
            return RateProbeResult(originalRate: original, results: results, restored: unchanged)
        }
        var results: [RateResult] = []
        var canceled = false
        for rate in rates {
            if Task.isCancelled {
                canceled = true
                break
            }
            if let advertised = route.advertisedRates, !advertised.contains(rate) {
                results.append(RateResult(sampleRate: rate, outcome: .notOffered))
                continue
            }
            results.append(await result(of: probe, rate: rate))
        }
        if Task.isCancelled { canceled = canceled || results.count < rates.count }
        let restored = await Task { await restore(probe, to: original) }.value
        return RateProbeResult(originalRate: original, results: results, restored: restored, canceled: canceled)
    }

    private static func result(of probe: any AudioRouteProbe, rate: Double) async -> RateResult {
        do throws(RouteProblem) {
            let trial = try await probe.trial(sampleRate: rate)
            return RateResult(sampleRate: rate, outcome: trial.actual == rate ? .accepted : .notOffered, actualRate: trial.actual)
        } catch {
            return RateResult(sampleRate: rate, outcome: .failed, reason: error.rawValue)
        }
    }

    /// Restores `rate` and says whether the route reads back at it.
    private static func restore(_ probe: any AudioRouteProbe, to rate: Double) async -> Bool {
        await probe.restore(sampleRate: rate)
        guard let route = try? await probe.route() else { return false }
        return route.sampleRate == rate
    }
}
