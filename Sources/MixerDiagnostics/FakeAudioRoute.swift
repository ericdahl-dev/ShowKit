import Synchronization

/// An audio route for tests and previews (#71): set up with the rates it offers (one, for an XR18 that only runs at
/// 48 kHz), rates that throw, no route at all, or a route that can't be read. It notes every trial and restore.
///
/// Like a real session call that gives up when its task is canceled, it skips a restore asked for from a canceled task,
/// so a test shows whether the rate probe restores from a task of its own.
public final class FakeAudioRoute: AudioRouteProbe {
    private struct State {
        var route: USBAudioFacts?
        var trials: [Double] = []
        var restores: [Double] = []
        var onTrial: (@Sendable (Double) -> Void)?
    }

    private let state: Mutex<State>
    private let offeredRates: [Double]
    private let failingRates: [Double: RouteProblem]
    private let routeProblem: RouteProblem?
    private let restoreWorks: Bool
    /// Whether the rate check may try rates here; false acts like the Mac probe before the person opts in.
    public let triesRates: Bool

    /// - Parameters:
    ///   - route: the route it starts with; nil for none.
    ///   - offeredRates: the rates a trial moves the route to. Any other leaves it where it is.
    ///   - failingRates: rates whose trial throws the given problem, leaving the route where it is.
    ///   - routeProblem: what reading the route throws, if anything.
    ///   - restoreWorks: false for a route that stays where it is when restored.
    ///   - triesRates: false for a route the rate check mustn't change (the Mac's, unless the person opts in).
    public init(route: USBAudioFacts?, offeredRates: [Double] = [], failingRates: [Double: RouteProblem] = [:],
                routeProblem: RouteProblem? = nil, restoreWorks: Bool = true, triesRates: Bool = true) {
        state = Mutex(State(route: route))
        self.offeredRates = offeredRates
        self.failingRates = failingRates
        self.routeProblem = routeProblem
        self.restoreWorks = restoreWorks
        self.triesRates = triesRates
    }

    /// The rates tried, in order.
    public var trials: [Double] { state.withLock { $0.trials } }
    /// The rates restored, in order. A restore skipped because its task was canceled isn't here.
    public var restores: [Double] { state.withLock { $0.restores } }
    /// The route's rate now; nil with no route.
    public var currentRate: Double? { state.withLock { $0.route?.sampleRate } }

    /// Called in the middle of each trial, on the trial's task, with the rate asked for: a test cancels from here.
    public var onTrial: (@Sendable (Double) -> Void)? {
        get { state.withLock { $0.onTrial } }
        set { state.withLock { $0.onTrial = newValue } }
    }

    public func route() async throws(RouteProblem) -> USBAudioFacts? {
        if let routeProblem { throw routeProblem }
        return state.withLock { $0.route }
    }

    public func trial(sampleRate: Double) async throws(RouteProblem) -> RateTrial {
        let (hook, current) = state.withLock { state -> ((@Sendable (Double) -> Void)?, Double?) in
            state.trials.append(sampleRate)
            return (state.onTrial, state.route?.sampleRate)
        }
        guard let current else { throw .noRoute }
        hook?(sampleRate)
        if let problem = failingRates[sampleRate] { throw problem }
        guard offeredRates.contains(sampleRate) else { return RateTrial(requested: sampleRate, actual: current) }
        state.withLock { $0.route?.sampleRate = sampleRate }
        return RateTrial(requested: sampleRate, actual: sampleRate)
    }

    public func restore(sampleRate: Double) async {
        guard !Task.isCancelled else { return }
        let restoreWorks = restoreWorks
        state.withLock { state in
            state.restores.append(sampleRate)
            if restoreWorks, state.route != nil { state.route?.sampleRate = sampleRate }
        }
    }
}
