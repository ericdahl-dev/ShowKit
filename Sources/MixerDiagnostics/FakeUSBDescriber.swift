// A USB describer for tests and previews (#71): it returns the description it was given.

/// Returns a fixed description, or nil for "no audio route".
public struct FakeUSBDescriber: USBDescriber {
    public let result: USBDescription?

    public init(_ result: USBDescription?) {
        self.result = result
    }

    public func describe() async -> USBDescription? { result }
}
