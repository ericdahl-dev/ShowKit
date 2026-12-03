#if canImport(Network)
import Foundation

/// Which Mixer inputs take their signal from USB instead of their preamp (SoundcheckPlayer #8): on an X-Air, input
/// channels 1-16 (`/ch/NN/preamp/rtnsw`) and the aux return (`/rtn/aux/preamp/rtnsw`). A virtual soundcheck switches
/// the Take's channels to USB, and afterwards puts back exactly what it read. Codable, so the app can keep what it
/// changed and offer to restore it even after a crash.
public struct USBReturnRouting: Equatable, Sendable, Codable {
    /// Input channel (from 1) to whether it takes USB. Only the channels read, or to be written.
    public var channels: [Int: Bool]
    /// Whether the aux return takes USB; nil when not read, or not to be written.
    public var auxReturn: Bool?

    public init(channels: [Int: Bool] = [:], auxReturn: Bool? = nil) {
        self.channels = channels
        self.auxReturn = auxReturn
    }

    public var isEmpty: Bool { channels.isEmpty && auxReturn == nil }

    /// The input a USB Channel (from 1) returns to on an XR18: USB 1-16 to channels 1-16, 17-18 to the aux return.
    public enum Input: Equatable, Hashable, Sendable {
        case channel(Int)
        case auxReturn
    }

    public static func xAirInput(ofUSBChannel usbChannel: Int) -> Input? {
        switch usbChannel {
        case 1...16: .channel(usbChannel)
        case 17, 18: .auxReturn
        default: nil
        }
    }

    /// The writes that put `usbChannels` on USB, from this routing as read: only inputs that aren't on USB already.
    /// Empty when nothing needs to change.
    public func switchingOn(usbChannels: Set<Int>) -> USBReturnRouting {
        var change = USBReturnRouting()
        for input in Set(usbChannels.compactMap(Self.xAirInput(ofUSBChannel:))) {
            switch input {
            case .channel(let number) where channels[number] != true: change.channels[number] = true
            case .auxReturn where auxReturn != true: change.auxReturn = true
            default: break
            }
        }
        return change
    }

    /// The writes that undo `change`, from this routing as read before it: each input `change` touched, back to what
    /// was read. An input that wasn't read goes back to its preamp (off), the desk's default.
    public func restoring(_ change: USBReturnRouting) -> USBReturnRouting {
        var restore = USBReturnRouting()
        for number in change.channels.keys { restore.channels[number] = channels[number] ?? false }
        if change.auxReturn != nil { restore.auxReturn = auxReturn ?? false }
        return restore
    }

    /// For the operator, before switching: "Channels 1-4, 7 and the aux return", "Channel 3", "The aux return".
    public var summary: String {
        let on = channels.filter(\.value).keys.sorted()
        var parts = Self.ranges(on)
        if !parts.isEmpty { parts[0] = (on.count == 1 ? "Channel " : "Channels ") + parts[0] }
        if auxReturn == true { parts.append(parts.isEmpty ? "The aux return" : "the aux return") }
        guard let last = parts.last else { return "Nothing" }
        return parts.count == 1 ? last : parts.dropLast().joined(separator: ", ") + " and " + last
    }

    private static func ranges(_ numbers: [Int]) -> [String] {
        var out: [String] = []
        var index = 0
        while index < numbers.count {
            var end = index
            while end + 1 < numbers.count, numbers[end + 1] == numbers[end] + 1 { end += 1 }
            out.append(end > index ? "\(numbers[index])-\(numbers[end])" : "\(numbers[index])")
            index = end + 1
        }
        return out
    }
}

/// A driver that can read and set which inputs take USB (SoundcheckPlayer #8). The X-Air first; the X32 and WING later.
public protocol USBReturnControl: Sendable {
    /// Reads every input's USB switch: channels 1-16 and, where the Mixer has one, the aux return.
    func usbReturns() async throws(MixerLinkProblem) -> USBReturnRouting
    /// Writes exactly the inputs `routing` lists, nothing else.
    func setUSBReturns(_ routing: USBReturnRouting) async
}
#endif
