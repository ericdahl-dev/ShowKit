import Foundation
import Observation

@MainActor
public protocol InputSwitchStore {
    func load() -> Data?
    func save(_ record: Data)
    func clear()
}

@MainActor
public final class InMemoryInputSwitchStore: InputSwitchStore {
    public var stored: Data?
    public init(_ stored: Data? = nil) { self.stored = stored }
    public func load() -> Data? { stored }
    public func save(_ record: Data) { stored = record }
    public func clear() { stored = nil }
}

public enum InputSwitchPlan: Equatable, Sendable {
    case notSetUp
    case unreachable(InputSwitchProblem)
    case nothingToSwitch
    case switchNeeded(InputSwitchRecord)
    case otherMixerPending(String)
    case blocksNotOffered
}

public enum InputSwitchResult: Equatable, Sendable {
    case confirmed
    case notConfirmed(USBReturnRouting)
    case unreachable(InputSwitchProblem)
    case trimsNotConfirmed(USBReturnTrims)
    case otherMixerPending(String)
    case restoreFirst
}

/// Stub so the tests build and fail on what they check.
@MainActor
@Observable
public final class InputSwitch {
    public var host: String?
    public private(set) var pending: InputSwitchRecord?
    public private(set) var restoreProblem: InputSwitchResult?
    @ObservationIgnored public var switchesBlocks = false

    public init(host: String?, store: any InputSwitchStore, attempts: Int = 3, pause: Duration = .milliseconds(150),
                mixer: @escaping (String) -> any InputSwitchMixer) {
        self.host = host
    }

    public var otherMixerPending: String? { nil }
    public func plan(usbChannels: Set<Int>) async -> InputSwitchPlan { .notSetUp }
    public func apply(_ record: InputSwitchRecord) async -> InputSwitchResult { .confirmed }
    public func restore() async -> InputSwitchResult? { nil }
    public func forget() {}
}
