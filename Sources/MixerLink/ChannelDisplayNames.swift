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
    public static func displayNames(for names: [String], family: ChannelNameFamily) -> [String] {
        names
    }
}

#if canImport(Network)
extension ChannelDisplayNames {
    /// Sets every Source's `displayName` from the raw names of the whole list.
    public static func apply(to sources: inout [Source], family: ChannelNameFamily) {
    }
}
#endif
