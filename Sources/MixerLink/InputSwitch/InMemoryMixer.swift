/// Stub so the tests build and fail on what they check.
public actor InMemoryMixer: InputSwitchMixer {
    public enum Write: Equatable, Sendable {
        case sources(USBReturnRouting)
        case trims(USBReturnTrims)
    }

    public private(set) var writes: [Write] = []
    public private(set) var queries = 0
    public private(set) var trimQueries = 0

    public static func xAir(sources: USBReturnRouting? = nil, trims: USBReturnTrims = USBReturnTrims(), answersAuxReturn: Bool = true) -> InMemoryMixer { InMemoryMixer() }
    public static func x32(banks: [Int] = [0, 1, 2, 3], table: X32InputBlocks.Table = .record) -> InMemoryMixer { InMemoryMixer() }

    public func capabilities() async throws(InputSwitchProblem) -> InputSwitchCapabilities { throw .other("stub") }
    public func usbReturns() async throws(InputSwitchProblem) -> USBReturnRouting { USBReturnRouting() }
    public func setUSBReturns(_ routing: USBReturnRouting) async {}
    public func usbTrims() async throws(InputSwitchProblem) -> USBReturnTrims { USBReturnTrims() }
    public func setUSBTrims(_ trims: USBReturnTrims) async {}
    public func banks(_ table: X32InputBlocks.Table) -> [Int] { [] }
    public func moveRecordPlaySwitch(to table: X32InputBlocks.Table) {}
    public func stopAnswering(_ problem: InputSwitchProblem = .noReply) {}
    public func stopAnswering(afterWrites: Int) {}
    public func answerAgain() {}
    public func loseWrites() {}
    public func loseWrites(ofBlocks: Set<Int>) {}
    public func lag(reads: Int) {}
}
