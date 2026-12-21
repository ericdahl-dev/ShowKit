// Pure: no Apple framework, so it builds and tests on Linux too.

/// The naming habits of a Mixer family, as far as channel names go. `MixerFamily` needs Network and so can't be used
/// where this has to run on Linux; `MixerFamily.channelNameFamily` maps one to the other.
public enum ChannelNameFamily: Sendable, Equatable {
    /// XR12, XR16, XR18 and MR18, which Mixing Station writes an icon number into the name of (ShowRecorder #1386).
    case xAir
    /// X32, M32 and anything else whose names are shown as the Mixer has them.
    case other
}

/// The name to show, and to name a Stem file after, for a channel name read from the Mixer (ShowRecorder #1386).
///
/// Mixing Station writes the icon number into the channel-name field of an X Air: a channel named "vibes" is stored as
/// "vibes_16", and "tom_2" as "tom_2_17". The icon number is not the channel number. The raw name stays what it is;
/// this gives the name to show.
public enum ChannelDisplayNames {
    /// The names to show for `names`, all read in one pass, in the same order.
    ///
    /// On an X Air, a name loses ONE trailing "_" and 1 or 2 ASCII digits ("vibes_16" shows as "vibes", "tom_2_17" as
    /// "tom_2"; "tom_2" alone shows as "tom"). It keeps its raw name when
    /// - nothing would be left ("_16"), or the character before the suffix is also "_" ("__16");
    /// - it has 3 or more digits ("vibes_123");
    /// - cutting it would make it the same as another channel's final name, cut or not ("kick" beside "kick_2"; "tom_1"
    ///   beside "tom_2"). Names are compared without regard to capitals, as Stem files are on a case-insensitive disk.
    ///   The same raw name on two USB Channels (one channel patched twice) is one name, not a clash.
    ///
    /// Other families show every name as read.
    public static func displayNames(for names: [String], family: ChannelNameFamily) -> [String] {
        guard family == .xAir else { return names }
        let cut: [String?] = names.map(strippingIconSuffix)
        // Cut whatever can be, then take back every cut that lands on another channel's final name. Taking one back can
        // bring another channel's raw name into the clash, so repeat until nothing moves; a cut is only ever taken back,
        // so this ends.
        var isCut = cut.map { $0 != nil }
        while true {
            func final(_ index: Int) -> String { isCut[index] ? cut[index]! : names[index] }
            let finals = names.indices.map { final($0).lowercased() }
            let takeBack = names.indices.filter { index in
                isCut[index]
                    && names.indices.contains { other in
                        finals[other] == finals[index] && names[other].lowercased() != names[index].lowercased()
                    }
            }
            if takeBack.isEmpty { break }
            for index in takeBack { isCut[index] = false }
        }
        return names.indices.map { isCut[$0] ? cut[$0]! : names[$0] }
    }

    /// `name` without its icon suffix, or nil when it has none the rule cuts.
    static func strippingIconSuffix(_ name: String) -> String? {
        let bytes = Array(name.utf8)
        let underscore = UInt8(ascii: "_")
        func isDigit(_ byte: UInt8) -> Bool { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) }
        for digits in [2, 1] {
            let marker = bytes.count - digits - 1
            // The marker needs a name before it, and that name must not end in "_" ("__16" is left as it is).
            guard marker >= 1, bytes[marker] == underscore, bytes[marker - 1] != underscore,
                  bytes[(marker + 1)...].allSatisfy(isDigit) else { continue }
            // Cut at a byte boundary; the name before is whole characters, since "_" and digits are one byte each.
            return String(decoding: bytes[..<marker], as: UTF8.self)
        }
        return nil
    }
}

#if canImport(Network)
extension ChannelDisplayNames {
    /// Sets every Source's `displayName` from the raw `name`s of the whole list, so one pass decides all of them.
    public static func apply(to sources: inout [Source], family: ChannelNameFamily) {
        let shown = displayNames(for: sources.map(\.name), family: family)
        for index in sources.indices { sources[index].displayName = shown[index] }
    }
}
#endif
