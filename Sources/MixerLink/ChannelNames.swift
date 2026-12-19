#if canImport(Network)
import Foundation
import OSC
#endif

// Reading and writing an input channel's name on the Mixer (#71), for Mixer Check's rename-with-restore check. The X
// Air and the X32 keep it at `/ch/NN/config/name`, NN zero-padded, as one OSC string: Bitfocus Companion's X Air and
// X32 modules write it there as a string, Maillot's X32 emulator keeps it there as a string, and the drivers already
// read names there from real desks (`MixerQueries.source`). The write is checked against the fake mixers only, not yet
// on a real desk.

/// What a channel name on the Mixer may hold.
public enum MixerChannelName {
    /// The longest name a channel keeps: 12 bytes of UTF-8 on the X Air and the X32 (12 plain letters; "é" takes two).
    public static let maxLength = 12

    /// Whether `name` can be written as it is: at most `maxLength` bytes of UTF-8, so a desk that keeps 12 characters
    /// never cuts it short (12 ASCII characters fit; "é" takes two). The empty name can be written: it is how an
    /// unnamed channel is put back.
    public static func isWritable(_ name: String) -> Bool {
        name.utf8.count <= maxLength
    }
}

#if canImport(Network)
/// A driver that reads and writes its input channels' names (#71): the X Air's 16 and the X32's and M32's 32. Not the
/// WING. Beside `USBRoutingControl`, and like it, a write reads the Mixer back, since OSC over UDP is never acknowledged.
public protocol ChannelNameControl: Sendable {
    /// How many input channels (`/ch/01` up) can be named. Input channels, not USB Channels: the X Air has 16 here,
    /// though it names 18 USB Channels (17 and 18 take the aux return's name).
    var nameableChannelCount: Int { get }
    /// Input channel `channel`'s name (from 1), as the Mixer has it now; "" for an unnamed channel. Throws for a
    /// channel outside `1...nameableChannelCount` without asking, and when the Mixer doesn't answer.
    func channelName(_ channel: Int) async throws(MixerLinkProblem) -> String
    /// Writes `name` to input channel `channel`, then reads the name back and returns it: the write landed only when
    /// that is `name`. Refuses, before anything is sent, a name that isn't writable (`MixerChannelName.isWritable`) or
    /// a channel outside `1...nameableChannelCount`. Throws when the read-back isn't answered, though the write may have
    /// landed: a caller that wrote should still put the old name back.
    func setChannelName(_ name: String, of channel: Int) async throws(MixerLinkProblem) -> String
}

/// The shared X Air and X32 way: one string at `/ch/NN/config/name`.
extension MixerQueries {
    static func channelNameAddress(_ channel: Int) -> String { String(format: "/ch/%02d/config/name", channel) }

    func channelName(_ channel: Int, of count: Int) async throws(MixerLinkProblem) -> String {
        guard count > 0, (1...count).contains(channel) else { throw .other("This mixer has no input channel \(channel)") }
        return try await string(at: Self.channelNameAddress(channel))
    }

    func setChannelName(_ name: String, of channel: Int, count: Int) async throws(MixerLinkProblem) -> String {
        guard MixerChannelName.isWritable(name) else {
            let most = MixerChannelName.maxLength
            throw .other("A channel name holds at most \(most) bytes (\(most) plain letters; \"é\" takes two)")
        }
        guard count > 0, (1...count).contains(channel) else { throw .other("This mixer has no input channel \(channel)") }
        await client.send(OSCMessage(Self.channelNameAddress(channel), [.string(name)]))
        return try await string(at: Self.channelNameAddress(channel))
    }
}

extension XAirDriver: ChannelNameControl {
    public var nameableChannelCount: Int { Self.channelCount }

    public func channelName(_ channel: Int) async throws(MixerLinkProblem) -> String {
        try await queries.channelName(channel, of: nameableChannelCount)
    }

    public func setChannelName(_ name: String, of channel: Int) async throws(MixerLinkProblem) -> String {
        try await queries.setChannelName(name, of: channel, count: nameableChannelCount)
    }
}

extension X32Driver: ChannelNameControl {
    public var nameableChannelCount: Int { Self.channelCount }

    public func channelName(_ channel: Int) async throws(MixerLinkProblem) -> String {
        try await queries.channelName(channel, of: nameableChannelCount)
    }

    public func setChannelName(_ name: String, of channel: Int) async throws(MixerLinkProblem) -> String {
        try await queries.setChannelName(name, of: channel, count: nameableChannelCount)
    }
}

/// Channel names on the found Mixer, so an app needn't know the family before it asks. Reads and writes find the Mixer
/// first when nothing has been found yet; a Mixer whose driver can't (the WING) throws and takes no write.
extension DetectingMixerDriver: ChannelNameControl {
    /// The found Mixer's count; 0 until a Mixer has been found (`identify`, or a read or write here), and for a Mixer
    /// whose driver can't name channels.
    public var nameableChannelCount: Int {
        (foundDriverIfAny as? any ChannelNameControl)?.nameableChannelCount ?? 0
    }

    public func channelName(_ channel: Int) async throws(MixerLinkProblem) -> String {
        try await nameControl().channelName(channel)
    }

    public func setChannelName(_ name: String, of channel: Int) async throws(MixerLinkProblem) -> String {
        try await nameControl().setChannelName(name, of: channel)
    }

    private func nameControl() async throws(MixerLinkProblem) -> any ChannelNameControl {
        guard let control = try await foundDriver() as? any ChannelNameControl else {
            throw .other("This mixer's channel names can't be read or set from here")
        }
        return control
    }
}
#endif
