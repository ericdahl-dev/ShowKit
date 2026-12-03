import Foundation

/// Stub so the tests build and fail on what they check.
public struct InputSwitchRecord: Codable, Equatable, Sendable {
    public enum Refusal: Error, Equatable, Sendable {
        case otherMixerPending(String)
        case restoreFirst
    }

    public internal(set) var host: String
    public internal(set) var read: USBReturnRouting
    public internal(set) var change: USBReturnRouting
    public internal(set) var readTrims: USBReturnTrims
    public internal(set) var trimChange: USBReturnTrims

    init(host: String, read: USBReturnRouting = USBReturnRouting(), change: USBReturnRouting = USBReturnRouting(),
         readTrims: USBReturnTrims = USBReturnTrims(), trimChange: USBReturnTrims = USBReturnTrims()) {
        self.host = host
        self.read = read
        self.change = change
        self.readTrims = readTrims
        self.trimChange = trimChange
    }

    public init?(stored: Data) { return nil }
    public func stored() -> Data { Data() }
    func merged(into earlier: InputSwitchRecord?) -> Result<InputSwitchRecord, Refusal> { .success(self) }
    var sourcesToRestore: USBReturnRouting { USBReturnRouting() }
    var trimsToRestore: USBReturnTrims { USBReturnTrims() }
}
