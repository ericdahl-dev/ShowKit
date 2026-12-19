import Foundation

// The redactor (#71): the core privacy guarantee of Mixer Check's raw data. Pure, and on bytes rather than strings, so
// binary replies that aren't UTF-8 are redacted too, and every offset is a byte offset.
//
// Every match is masked at the same length and nothing is re-encoded, so OSC padding, blob sizes and length prefixes
// stay valid: in text, each digit or hex digit of an address becomes `x` (dots, colons and dashes stay); a known
// address in binary becomes zero bytes; a network name, a serial or a denied value becomes all `x`. Every match is found
// before any is masked, then all are masked at once, so one pattern can't hide another (an IPv6 address with an IPv4
// tail is one match, not a broken half of each). Known addresses are found on the bytes as they are; the text patterns
// read a copy with the OSC structure (type tags, number arguments, padding, blob sizes, bundle framing) set to NUL, so a
// text match never takes a structure byte, and OSC that decodes before masking decodes after. That holds only for bytes
// that read as OSC to their end; anything else is all text. Number arguments are left as they are, a trade-off that keeps
// their values intact: type tags that misdescribe their bytes (`,ii` followed by text, or an int that isn't there) can
// make text read as a number, and an address in it is then not masked.
//
// The patterns lean toward masking: a four-part firmware version such as 2.1.0.12 looks like an IPv4 address and is
// masked, a documented false positive. What they can't see: an address written in another form, such as an X32 node
// reply's space-separated `192 168 1 62`. The parameter dump never reads `-prefs`, where those live, and the denylist
// drops them should one come back anyway.

/// What the redactor knows about the network, beyond the patterns it finds by itself.
public struct RedactionContext: Sendable, Equatable {
    /// Addresses to mask wherever they appear as binary: 4 bytes (IPv4, in both byte orders) or 16 (IPv6). Usually
    /// `networkAddresses(device:mixer:netmask:)`, plus the device's IPv6 addresses.
    public var knownAddresses: [[UInt8]]
    /// The Mixer's network name, as `/xinfo`, `/status`, `WING?`, `/?` or `devinfo devicename` reported it, masked by
    /// value in any case. Names shorter than 2 bytes are ignored: masking every "A" would wreck the data and hide
    /// nothing.
    public var networkNames: [String]

    public init(knownAddresses: [[UInt8]] = [], networkNames: [String] = []) {
        self.knownAddresses = knownAddresses
        self.networkNames = networkNames
    }

    /// Nothing known: the text patterns, the WING serial and the denied Ui values only.
    public static let none = RedactionContext()

    /// The IPv4 addresses to mask in binary: the device's and the Mixer's, the netmask, the broadcast address and the
    /// gateway guess (the subnet's `.1`), each once. Without a netmask the subnet is taken as a /24.
    public static func networkAddresses(device: [UInt8]?, mixer: [UInt8]?, netmask: [UInt8]?) -> [[UInt8]] {
        var addresses = [device, mixer, netmask].compactMap { $0 }.filter { $0.count == 4 }
        if let base = [device, mixer].compactMap({ $0 }).first(where: { $0.count == 4 }) {
            let mask = netmask.flatMap { $0.count == 4 ? $0 : nil } ?? [255, 255, 255, 0]
            let network = zip(base, mask).map { $0 & $1 }
            addresses.append(zip(network, mask).map { $0 | ~$1 })
            var gateway = network
            gateway[3] |= 1
            addresses.append(gateway)
        }
        var seen = Set<[UInt8]>()
        return addresses.filter { seen.insert($0).inserted }
    }
}

/// Masks addresses, names and serials in raw bytes, and drops what the privacy denylist names.
public enum Redactor {
    /// The masked bytes, the same length as the input, and where they were masked, by offset.
    public static func redact(_ bytes: [UInt8], context: RedactionContext) -> (bytes: [UInt8], redactions: [Redaction]) {
        // The text patterns read a copy with OSC structure (type tags, number arguments, string and blob padding, blob
        // sizes, bundle headers) set to NUL, so a match never starts in it or runs into it: a blob size of 49 is "1",
        // and must not become the first digit of the 92.168.1.5 after it. Binary addresses are found on the bytes as
        // they are, since an address sent as an int argument is what they're for.
        var text = bytes
        for range in oscStructureRanges(bytes) {
            for index in range { text[index] = 0 }
        }
        var matches: [Redaction] = []
        matches += ipv6Matches(text)
        matches += ipv4Matches(text)
        matches += macMatches(text)
        matches += wingIdentityMatches(text)
        matches += uiDeniedValueMatches(text)
        matches += networkNameMatches(text, names: context.networkNames, skipping: oscFramingRanges(bytes))
        matches += binaryMatches(bytes, addresses: context.knownAddresses)

        var output = bytes
        for match in matches {
            for index in match.offset..<(match.offset + match.length) {
                output[index] = masked(output[index], kind: match.kind)
            }
        }
        return (output, merged(matches))
    }

    /// Redacted bytes for the report: dropped whole when the address (given, read from the front of an OSC message with
    /// or without a slash, from any message in an OSC bundle, or from inside an X32 `node` reply) is on the privacy
    /// denylist, when such a bundle or reply can't be read to check, or when the bytes start like an OSC address (with
    /// `/`) whose end can't be found; otherwise masked, then cut to `limit` bytes. Masking comes before the cut, so an
    /// address the cut runs through is already masked. With `decodeAs`, the kept (masked) bytes are also decoded for the
    /// report's view.
    ///
    /// Pass whole lines or whole messages, never a partial read from a TCP stream: the patterns and the denylist see
    /// only the bytes they're given, so a Soundcraft Ui `SETS^settings.wifi.pass` read apart from its `^hunter2` line
    /// end would keep the value.
    public static func capture(_ bytes: [UInt8], address: String? = nil, context: RedactionContext, limit: Int = .max,
                               decodeAs format: RawFormat? = nil) -> RawBytes {
        let deniedAddress = address.map { PrivacyDenylist.isDenied($0) } ?? false
        let deniedMessage = oscAddress(at: bytes).map { PrivacyDenylist.isDenied(oscAddress: $0) } ?? false
        if deniedAddress || deniedMessage || oscAddressIsDeniedOrUnreadable(bytes) || oscHoldsDeniedAddress(bytes) {
            return RawBytes(base64: "", length: 0, originalLength: bytes.count, droppedForPrivacy: true)
        }
        let (masked, redactions) = redact(bytes, context: context)
        let kept = Array(masked.prefix(max(0, limit)))
        let clipped = redactions.compactMap { redaction -> Redaction? in
            guard redaction.offset < kept.count else { return nil }
            return Redaction(offset: redaction.offset, length: min(redaction.length, kept.count - redaction.offset), kind: redaction.kind)
        }
        return RawBytes(base64: Data(kept).base64EncodedString(), length: kept.count, originalLength: bytes.count, redactions: clipped,
                        decoded: format.map { RawDecoders.decode(kept, as: $0) })
    }

    /// Whether OSC bytes hold a denied address the front of the bytes doesn't show: a message in a bundle, or the path
    /// an X32 `node` reply answers for (the first word of its string, since the reply's own address is "node"). A
    /// bundle or a node reply too broken to check counts as denied.
    static func oscHoldsDeniedAddress(_ bytes: [UInt8]) -> Bool {
        let isBundle = bytes.starts(with: Array("#bundle".utf8) + [0])
        let isNode = ["node", "/node"].contains(oscAddress(at: bytes))
        guard isBundle || isNode else { return false }
        do {
            return try RawOSCDecoder.decode(bytes).contains { message in
                if PrivacyDenylist.isDenied(oscAddress: message.address) { return true }
                guard message.address == "node" || message.address == "/node" else { return false }
                guard let text = message.arguments.first(where: { $0.type == "s" })?.value,
                      let path = text.split(separator: " ").first else { return true }
                return PrivacyDenylist.isDenied(oscAddress: String(path))
            }
        } catch {
            return true
        }
    }

    /// Bytes read from an address, for the report. The address string stays (masked like any text), even when the
    /// bytes are dropped for privacy.
    public static func entry(address: String, bytes: [UInt8], context: RedactionContext, limit: Int = .max) -> AddressedRaw {
        let raw = capture(bytes, address: address, context: context, limit: limit)
        let maskedAddress = String(decoding: redact(Array(address.utf8), context: context).bytes, as: UTF8.self)
        return AddressedRaw(address: maskedAddress, bytes: raw)
    }

    // MARK: Masking

    private static func masked(_ byte: UInt8, kind: RedactionKind) -> UInt8 {
        switch kind {
        case .ipv4Text, .ipv6Text, .macText: isHex(byte) ? x : byte
        case .knownAddressBinary: 0
        // A network name, a serial, a denied value, and any kind this build doesn't know: every byte.
        default: x
        }
    }

    /// The matches by offset, leaving out any inside another (an IPv6 address's IPv4 tail, an address in a denied value).
    private static func merged(_ matches: [Redaction]) -> [Redaction] {
        let sorted = matches.sorted { ($0.offset, -$0.length) < ($1.offset, -$1.length) }
        var result: [Redaction] = []
        for match in sorted {
            if let last = result.last, match.offset + match.length <= last.offset + last.length { continue }
            result.append(match)
        }
        return result
    }

    // MARK: Text patterns

    private static let x = UInt8(ascii: "x")
    private static let dot = UInt8(ascii: ".")
    private static let colon = UInt8(ascii: ":")

    static func isDigit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) }

    static func isHex(_ byte: UInt8) -> Bool { isDigit(byte) || (0x41...0x46).contains(byte) || (0x61...0x66).contains(byte) }

    /// Four groups of 1 to 3 digits, each at most 255, joined by dots. Neither neighbor may be a digit; a dot neighbor
    /// is allowed only when no digit sits beyond it, so the address that ends a sentence is masked and 1.2.3.4.5 isn't.
    static func ipv4Matches(_ bytes: [UInt8]) -> [Redaction] {
        var matches: [Redaction] = []
        var start = 0
        while start < bytes.count {
            if isDigit(bytes[start]), !continuesNumber(bytes, before: start), let end = ipv4End(bytes, from: start),
               !continuesNumber(bytes, after: end) {
                matches.append(Redaction(offset: start, length: end - start, kind: .ipv4Text))
                start = end
            } else {
                start += 1
            }
        }
        return matches
    }

    /// Where an IPv4 address starting at `start` ends, or nil when there's none.
    private static func ipv4End(_ bytes: [UInt8], from start: Int) -> Int? {
        var index = start
        for group in 0..<4 {
            if group > 0 {
                guard index < bytes.count, bytes[index] == dot else { return nil }
                index += 1
            }
            var value = 0
            var digits = 0
            while index < bytes.count, isDigit(bytes[index]), digits < 3 {
                value = value * 10 + Int(bytes[index] - 0x30)
                digits += 1
                index += 1
            }
            guard digits > 0, value <= 255 else { return nil }
        }
        return index
    }

    /// Whether a digit, or a dot with a digit beyond it, comes just before `index`.
    private static func continuesNumber(_ bytes: [UInt8], before index: Int) -> Bool {
        guard index > 0 else { return false }
        let previous = bytes[index - 1]
        return isDigit(previous) || (previous == dot && index > 1 && isDigit(bytes[index - 2]))
    }

    /// Whether a digit, or a dot with a digit beyond it, comes at `index`.
    private static func continuesNumber(_ bytes: [UInt8], after index: Int) -> Bool {
        guard index < bytes.count else { return false }
        let next = bytes[index]
        return isDigit(next) || (next == dot && index + 1 < bytes.count && isDigit(bytes[index + 1]))
    }

    /// IPv6 addresses: each run of hex digits, colons and dots, with a lone colon or dot trimmed from either end, that is
    /// an address with `::` or exactly eight groups, optionally ending in an IPv4 address. A `%zone` after it and the
    /// brackets of `[fe80::1]:80` are left as they are. When the whole run isn't an address, a label may be glued to its
    /// front (`ipv6:2001:db8:…`, `deadfe80::1`), so the longest address ending where the run ends is masked instead.
    static func ipv6Matches(_ bytes: [UInt8]) -> [Redaction] {
        var matches: [Redaction] = []
        var index = 0
        while index < bytes.count {
            guard isHex(bytes[index]) || bytes[index] == colon || bytes[index] == dot else {
                index += 1
                continue
            }
            var end = index
            while end < bytes.count, isHex(bytes[end]) || bytes[end] == colon || bytes[end] == dot { end += 1 }
            var start = index
            index = end
            if start + 1 < end, bytes[start] == colon, bytes[start + 1] != colon { start += 1 }
            while end > start, bytes[end - 1] == dot { end -= 1 }
            if end - 1 > start, bytes[end - 1] == colon, bytes[end - 2] != colon { end -= 1 }
            for found in ipv6Ranges(bytes, start: start, end: end) {
                matches.append(Redaction(offset: found.lowerBound, length: found.count, kind: .ipv6Text))
            }
        }
        return matches
    }

    /// The IPv6 addresses within the run `start..<end`: the whole run when it is one; otherwise every span that is an
    /// address, joined where they overlap. A span starts at the run's start, just after a colon, up to 4 hex digits
    /// before a colon (a group whose front is a label's last letters), or at a `::` just after a label's colon, and ends
    /// at the run's end or just before a colon. When a label glued to the front makes nine groups (`mac:9:0:…:e9`),
    /// either eight could be the address, so both are masked: the union leans toward masking, and can take a label's
    /// last hex digits with it (`ipv6:` becomes `ipvx:`). An address is at most 45 characters, so only spans that short
    /// are tried.
    private static func ipv6Ranges(_ bytes: [UInt8], start: Int, end: Int) -> [Range<Int>] {
        if isIPv6(bytes, start..<end) { return [start..<end] }
        guard end - start > 2 else { return [] }
        var ends = [end]
        for index in stride(from: end - 1, to: start, by: -1) where bytes[index] == colon && isHex(bytes[index - 1]) {
            ends.append(index)
        }
        var ranges: [Range<Int>] = []
        // `ends` is descending and the candidates ascend, so as the candidate moves right, ends that were out of reach
        // come within 45 bytes: the first end in reach (the longest span) moves toward the front of `ends`, never back.
        // Each candidate tries only the ends between it and 45 bytes past it, so a long run takes linear time.
        var firstInReach = ends.count
        // The colons before each offset in the run, so a span with more than 8 colons (too many for an address) or
        // fewer than 2 is passed over without being read.
        var colonsBefore = [0]
        colonsBefore.reserveCapacity(end - start + 1)
        for index in start..<end { colonsBefore.append(colonsBefore[colonsBefore.count - 1] + (bytes[index] == colon ? 1 : 0)) }
        for candidate in start..<end where isStart(bytes, candidate, run: start..<end) {
            while firstInReach > 0, ends[firstInReach - 1] - candidate <= 45 { firstInReach -= 1 }
            // The longest address from this start; a shorter one from it lies inside.
            for candidateEnd in ends[firstInReach...] {
                guard candidateEnd > candidate else { break }
                let colons = colonsBefore[candidateEnd - start] - colonsBefore[candidate - start]
                if colons > 8 { continue }
                if colons < 2 { break }
                if isIPv6(bytes, candidate..<candidateEnd) {
                    if let last = ranges.last, last.upperBound >= candidate {
                        ranges[ranges.count - 1] = last.lowerBound..<max(last.upperBound, candidateEnd)
                    } else {
                        ranges.append(candidate..<candidateEnd)
                    }
                    break
                }
            }
        }
        return ranges
    }

    /// Whether an IPv6 address may start at `index` in a run of hex digits, colons and dots: at the run's start, just
    /// after a colon, up to 4 hex digits before a colon, or at a `::` just after a label's colon (`ip:::1`).
    private static func isStart(_ bytes: [UInt8], _ index: Int, run: Range<Int>) -> Bool {
        if index == run.lowerBound { return true }
        if bytes[index] == colon {
            return index + 1 < run.upperBound && bytes[index + 1] == colon && bytes[index - 1] == colon
        }
        guard isHex(bytes[index]) else { return false }
        if bytes[index - 1] == colon { return true }
        // Up to 5 hex digits are read: enough to know, so a long run of hex digits takes linear time.
        var groupEnd = index
        while groupEnd < run.upperBound, groupEnd - index <= 4, isHex(bytes[groupEnd]) { groupEnd += 1 }
        return groupEnd - index <= 4 && groupEnd < run.upperBound && bytes[groupEnd] == colon
    }

    static func isIPv6(_ run: [UInt8]) -> Bool { isIPv6(run, 0..<run.count) }

    /// Whether `bytes[range]` is an IPv6 address, read in place: no copy and no string, since the search tries many spans.
    static func isIPv6(_ bytes: [UInt8], _ range: Range<Int>) -> Bool {
        // At most 45 characters (eight groups with an IPv4 tail) and 8 colons (`1:2:3:4:5:6:7::`).
        guard range.count <= 45 else { return false }
        var colons = 0
        var hasHex = false
        // Where the first `::` starts, read left to right; a second one makes three halves.
        var doubleColon: Int?
        var index = range.lowerBound
        while index < range.upperBound {
            let byte = bytes[index]
            if byte == colon {
                colons += 1
                if index + 1 < range.upperBound, bytes[index + 1] == colon {
                    guard doubleColon == nil else { return false }
                    doubleColon = index
                    colons += 1
                    index += 2
                    continue
                }
            } else if isHex(byte) {
                hasHex = true
            }
            index += 1
        }
        guard hasHex, (2...8).contains(colons) else { return false }
        let halves = doubleColon.map { [range.lowerBound..<$0, ($0 + 2)..<range.upperBound] } ?? [range]
        var groups = 0
        for (halfIndex, half) in halves.enumerated() where !half.isEmpty {
            var partStart = half.lowerBound
            var partEnd = half.lowerBound
            while partEnd <= half.upperBound {
                guard partEnd == half.upperBound || bytes[partEnd] == colon else {
                    partEnd += 1
                    continue
                }
                let part = partStart..<partEnd
                let isLast = halfIndex == halves.count - 1 && partEnd == half.upperBound
                var hasDot = false
                var allHex = true
                for partIndex in part {
                    if bytes[partIndex] == dot { hasDot = true } else if !isHex(bytes[partIndex]) { allHex = false }
                }
                if hasDot {
                    guard isLast, isIPv4(bytes, part) else { return false }
                    groups += 2
                } else {
                    guard (1...4).contains(part.count), allHex else { return false }
                    groups += 1
                }
                partStart = partEnd + 1
                partEnd += 1
            }
        }
        return halves.count == 2 ? groups <= 7 : groups == 8
    }

    /// Whether `bytes[range]` is exactly four groups of 1 to 3 digits, each at most 255, joined by dots.
    private static func isIPv4(_ bytes: [UInt8], _ range: Range<Int>) -> Bool {
        var groups = 0
        var digits = 0
        var value = 0
        for index in range {
            let byte = bytes[index]
            if byte == dot {
                guard digits > 0 else { return false }
                groups += 1
                digits = 0
                value = 0
            } else {
                guard isDigit(byte), digits < 3 else { return false }
                value = value * 10 + Int(byte - 0x30)
                digits += 1
                guard value <= 255 else { return false }
            }
        }
        return digits > 0 && groups == 3
    }

    /// MAC addresses: in each run of hex digits joined by one separator (`:` or `-`), each stretch of six or more
    /// pairs of hex digits is masked whole. A label glued to the front is left out where it can be told apart: a first
    /// pair touching a letter (`MAC:00:…`) is left out when six pairs follow it, and a first group longer than a pair
    /// (`AC00:11:…`) gives its last two digits as the sixth pair when five pairs follow.
    static func macMatches(_ bytes: [UInt8]) -> [Redaction] {
        var matches: [Redaction] = []
        for separator in [colon, UInt8(ascii: "-")] {
            var index = 0
            while index < bytes.count {
                guard isHex(bytes[index]) || bytes[index] == separator else {
                    index += 1
                    continue
                }
                var end = index
                while end < bytes.count, isHex(bytes[end]) || bytes[end] == separator { end += 1 }
                matches += macMatches(bytes, run: index..<end, separator: separator)
                index = end
            }
        }
        return matches
    }

    /// The MAC addresses in one run of hex digits and `separator`s.
    private static func macMatches(_ bytes: [UInt8], run: Range<Int>, separator: UInt8) -> [Redaction] {
        var groups: [Range<Int>] = []
        var groupStart = run.lowerBound
        for index in run where bytes[index] == separator {
            groups.append(groupStart..<index)
            groupStart = index + 1
        }
        groups.append(groupStart..<run.upperBound)
        let gluedToLabel = run.lowerBound > 0 && isAlphanumeric(bytes[run.lowerBound - 1])

        var matches: [Redaction] = []
        var first = 0
        while first < groups.count {
            let isPair = { (index: Int) in groups[index].count == 2 }
            guard isPair(first) else {
                first += 1
                continue
            }
            var last = first
            while last + 1 < groups.count, isPair(last + 1) { last += 1 }
            let pairs = last - first + 1
            // A first pair touching a letter is a label's last letters (MAC:00:…) when six pairs follow it, and the
            // address's first pair (xaa:bb:…) when only five do.
            let skipsLabel = first == 0 && gluedToLabel && pairs >= 7
            if pairs >= 6 {
                let from = groups[skipsLabel ? 1 : first].lowerBound
                matches.append(Redaction(offset: from, length: groups[last].upperBound - from, kind: .macText))
            } else if pairs == 5, first == 1, groups[0].count > 2 {
                let start = groups[0].upperBound - 2
                matches.append(Redaction(offset: start, length: groups[last].upperBound - start, kind: .macText))
            }
            first = last + 1
        }
        return matches
    }

    // MARK: Replies and values

    /// The WING identity reply, `WING,<ip>,<name>,<model>,<serial>,<fw>` (the prefix in any case, and even with a letter
    /// glued to its front, leaning toward masking: so `wing,` inside an ordinary word, as in `Showing, 3 items, ok`, masks
    /// the fields after it too, on purpose). The address is the IPv4 pattern's; the reply ends at a line end, a NUL or
    /// the end of the bytes. When in doubt, a field is masked:
    /// - Empty or blank fields at the end are left out, then the right-most field that is a known model code (`ngc-full`,
    ///   `wing-rack`, `wing-compact` or `wing-bk`, in any case, spaces around it allowed) anchors the reply. A name or a
    ///   serial merely shaped like one (`stage-left`, `s-12345`) isn't taken for it. Everything between the address and the model is the name, commas
    ///   and all, masked whole. Every field after the model is masked as the serial, except a last field that looks
    ///   like a dotted version and isn't the first after the model: the firmware stays.
    /// - Without a known model, everything after the address is masked, commas and all.
    static func wingIdentityMatches(_ bytes: [UInt8]) -> [Redaction] {
        let prefix = Array("wing,".utf8)
        let lowered = bytes.map(lowercased)
        var matches: [Redaction] = []
        var start = 0
        while let found = firstIndex(of: prefix, in: lowered, from: start) {
            start = found + prefix.count
            var replyEnd = start
            while replyEnd < bytes.count, !isLineEnd(bytes[replyEnd]) { replyEnd += 1 }
            var fields: [Range<Int>] = []
            var fieldStart = start
            for index in start..<replyEnd where bytes[index] == UInt8(ascii: ",") {
                fields.append(fieldStart..<index)
                fieldStart = index + 1
            }
            fields.append(fieldStart..<replyEnd)
            while fields.count > 1, trimmed(bytes[fields[fields.count - 1]]).isEmpty { fields.removeLast() }
            // Name, model, serial and firmware: the fields after the address.
            let rest = Array(fields.dropFirst())
            guard let first = rest.first, let last = rest.last else {
                start = replyEnd
                continue
            }
            guard let model = rest.lastIndex(where: { isWingModel(trimmed(bytes[$0])) }) else {
                // No model to tell the name from the serial: all of it, commas and all, since the name may hold commas.
                let all = first.lowerBound..<last.upperBound
                if !all.isEmpty { matches.append(Redaction(offset: all.lowerBound, length: all.count, kind: .serial)) }
                start = replyEnd
                continue
            }
            if model > 0 {
                let name = first.lowerBound..<rest[model - 1].upperBound
                if !name.isEmpty { matches.append(Redaction(offset: name.lowerBound, length: name.count, kind: .networkName)) }
            }
            var serials = rest[(model + 1)...]
            if serials.count >= 2, let last = serials.last, looksLikeVersion(trimmed(bytes[last])) { serials = serials.dropLast() }
            for field in serials where !field.isEmpty {
                matches.append(Redaction(offset: field.lowerBound, length: field.count, kind: .serial))
            }
            start = replyEnd
        }
        return matches
    }

    /// The field without the spaces and tabs around it.
    private static func trimmed(_ field: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        let isBlank = { (byte: UInt8) in byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t") }
        guard let first = field.firstIndex(where: { !isBlank($0) }), let last = field.lastIndex(where: { !isBlank($0) }) else {
            return field[field.endIndex...]
        }
        return field[first...last]
    }

    /// The WING model codes a `WING?` reply names, as `MixerFamily` in MixerLink lists them.
    private static let wingModels = ["ngc-full", "wing-rack", "wing-compact", "wing-bk"].map { Array($0.utf8) }

    /// Whether a field is a known WING model code, in any case.
    private static func isWingModel(_ field: ArraySlice<UInt8>) -> Bool {
        let lowered = field.map(lowercased)
        return wingModels.contains(lowered)
    }

    /// Whether a field looks like a firmware version: a digit first, and at least one dot.
    private static func looksLikeVersion(_ field: ArraySlice<UInt8>) -> Bool {
        guard let first = field.first, isDigit(first) else { return false }
        return field.contains(dot)
    }

    /// Soundcraft Ui `SETD^key^value` and `SETS^key^value` lines whose key is on the denylist: the value, up to the line
    /// end, is masked whole.
    static func uiDeniedValueMatches(_ bytes: [UInt8]) -> [Redaction] {
        var matches: [Redaction] = []
        let caret = UInt8(ascii: "^")
        for marker in ["SETD^", "SETS^"].map({ Array($0.utf8) }) {
            var start = 0
            while let found = firstIndex(of: marker, in: bytes, from: start) {
                let keyStart = found + marker.count
                start = keyStart
                var keyEnd = keyStart
                while keyEnd < bytes.count, bytes[keyEnd] != caret, !isLineEnd(bytes[keyEnd]) { keyEnd += 1 }
                guard keyEnd < bytes.count, bytes[keyEnd] == caret else { continue }
                let key = String(decoding: bytes[keyStart..<keyEnd], as: UTF8.self)
                guard PrivacyDenylist.isDenied(uiKey: key) else { continue }
                var valueEnd = keyEnd + 1
                while valueEnd < bytes.count, !isLineEnd(bytes[valueEnd]) { valueEnd += 1 }
                if valueEnd > keyEnd + 1 {
                    matches.append(Redaction(offset: keyEnd + 1, length: valueEnd - keyEnd - 1, kind: .deniedValue))
                }
            }
        }
        return matches
    }

    /// Each network name, wherever it appears, in any ASCII case, except where it would overlap `skipped` (an OSC
    /// message's address and type tags, which name no Mixer, and which masking would make unreadable).
    static func networkNameMatches(_ bytes: [UInt8], names: [String], skipping skipped: [Range<Int>] = []) -> [Redaction] {
        var matches: [Redaction] = []
        for name in names {
            let pattern = Array(name.utf8).map(lowercased)
            guard pattern.count >= 2 else { continue }
            let lowered = bytes.map(lowercased)
            var start = 0
            while let found = firstIndex(of: pattern, in: lowered, from: start) {
                let match = found..<(found + pattern.count)
                if !skipped.contains(where: { $0.overlaps(match) }) {
                    matches.append(Redaction(offset: found, length: pattern.count, kind: .networkName))
                }
                start = found + 1
            }
        }
        return matches
    }

    /// The parts of OSC bytes that frame the data rather than carry it: a message's address and type-tag string with
    /// their padding, and a bundle's header, time tag and element sizes (with the framing of each element, nested to
    /// depth 2). A message counts only with an address of printable ASCII without spaces and a type-tag string of
    /// letters, each zero-padded, so a text line that merely holds a NUL is masked as usual. Empty when the bytes don't
    /// read as OSC.
    static func oscFramingRanges(_ bytes: [UInt8]) -> [Range<Int>] {
        oscFramingRanges(bytes, in: 0..<bytes.count, depth: 0)
    }

    private static func oscFramingRanges(_ bytes: [UInt8], in range: Range<Int>, depth: Int) -> [Range<Int>] {
        let bundleHeader = Array("#bundle".utf8) + [0]
        if bytes[range].starts(with: bundleHeader) {
            guard depth < 2, range.count >= 16 else { return [] }
            var ranges = [range.lowerBound..<(range.lowerBound + 16)]
            var index = range.lowerBound + 16
            while index + 4 <= range.upperBound {
                let size = bytes[index..<(index + 4)].reduce(0) { $0 << 8 | Int($1) }
                ranges.append(index..<(index + 4))
                index += 4
                guard size >= 0, size <= range.upperBound - index else { break }
                ranges += oscFramingRanges(bytes, in: index..<(index + size), depth: depth + 1)
                index += size
            }
            return ranges
        }
        guard let first = range.first, bytes[first] != UInt8(ascii: "#"),
              let addressEnd = paddedStringEnd(bytes, from: first, in: range, allowing: { (0x21...0x7e).contains($0) }),
              addressEnd < range.upperBound, bytes[addressEnd] == UInt8(ascii: ","),
              let tagsEnd = paddedStringEnd(bytes, from: addressEnd, in: range, allowing: { $0 == UInt8(ascii: ",") || isTypeTag($0) }) else { return [] }
        return [first..<tagsEnd]
    }

    /// Where a zero-padded OSC string starting at `start` ends, past its NUL and its padding to a multiple of 4 from the
    /// message start, or nil when it has no NUL, holds a byte `allowing` refuses, or its padding isn't zeros.
    private static func paddedStringEnd(_ bytes: [UInt8], from start: Int, in range: Range<Int>,
                                        allowing allowed: (UInt8) -> Bool) -> Int? {
        guard start < range.upperBound, let nul = bytes[start..<range.upperBound].firstIndex(of: 0), nul > start,
              bytes[start..<nul].allSatisfy(allowed) else { return nil }
        let end = range.lowerBound + (nul - range.lowerBound + 4) / 4 * 4
        guard end <= range.upperBound, bytes[nul..<end].allSatisfy({ $0 == 0 }) else { return nil }
        return end
    }

    /// The bytes of OSC that hold its structure rather than text, which the text patterns must not read as part of an
    /// address: a message's type-tag string, the NULs and padding after its address and string arguments, the bytes of
    /// its number arguments (`i f h t d`), a blob's size and padding, and a bundle's header, time tag and element sizes.
    /// Only when the whole packet reads as OSC to its end, as `RawOSCDecoder` reads it (bundles nested to depth 2), with
    /// every padding byte a NUL and every type tag one the decoder knows: then whatever decodes before masking decodes
    /// after. Anything else, such as `OK\0192.168.1.5` or a MIDI message before text, has no structure, and the text
    /// patterns read all of it. The address itself is always text: an address in it is masked like any other, and that
    /// keeps it readable.
    static func oscStructureRanges(_ bytes: [UInt8]) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        return oscStructure(bytes, in: 0..<bytes.count, depth: 0, into: &ranges) ? ranges : []
    }

    /// Adds the structure of the OSC element in `range` to `ranges`; false when the element isn't OSC to its end.
    private static func oscStructure(_ bytes: [UInt8], in range: Range<Int>, depth: Int, into ranges: inout [Range<Int>]) -> Bool {
        let bundleHeader = Array("#bundle".utf8) + [0]
        if bytes[range].starts(with: bundleHeader) {
            guard depth < 2, range.count >= 16 else { return false }
            ranges.append(range.lowerBound..<(range.lowerBound + 16))
            var index = range.lowerBound + 16
            while index < range.upperBound {
                guard range.upperBound - index >= 4 else { return false }
                let size = Int(Int32(bitPattern: word(bytes, at: index)))
                guard size > 0, size <= range.upperBound - index - 4 else { return false }
                ranges.append(index..<(index + 4))
                index += 4
                guard oscStructure(bytes, in: index..<(index + size), depth: depth + 1, into: &ranges) else { return false }
                index += size
            }
            return true
        }
        // The address: its NUL and padding.
        guard let address = paddedString(bytes, from: range.lowerBound, in: range), address.nul > range.lowerBound else { return false }
        ranges.append(address.nul..<address.end)
        var index = address.end
        guard index < range.upperBound else { return true }
        // The type-tag string, whole.
        guard bytes[index] == UInt8(ascii: ","), let tags = paddedString(bytes, from: index, in: range) else { return false }
        ranges.append(index..<tags.end)
        let tagBytes = bytes[(index + 1)..<tags.nul]
        index = tags.end
        for tag in tagBytes {
            switch tag {
            case UInt8(ascii: "i"), UInt8(ascii: "f"), UInt8(ascii: "h"), UInt8(ascii: "t"), UInt8(ascii: "d"):
                let size = tag == UInt8(ascii: "i") || tag == UInt8(ascii: "f") ? 4 : 8
                guard size <= range.upperBound - index else { return false }
                ranges.append(index..<(index + size))
                index += size
            case UInt8(ascii: "s"), UInt8(ascii: "S"):
                guard index < range.upperBound, let string = paddedString(bytes, from: index, in: range) else { return false }
                ranges.append(string.nul..<string.end)
                index = string.end
            case UInt8(ascii: "b"):
                guard 4 <= range.upperBound - index else { return false }
                let size = Int(Int32(bitPattern: word(bytes, at: index)))
                guard size >= 0, size <= range.upperBound - index - 4 else { return false }
                ranges.append(index..<(index + 4))
                let dataEnd = index + 4 + size
                let end = dataEnd + (4 - size % 4) % 4
                guard end <= range.upperBound, bytes[dataEnd..<end].allSatisfy({ $0 == 0 }) else { return false }
                ranges.append(dataEnd..<end)
                index = end
            case UInt8(ascii: "T"), UInt8(ascii: "F"), UInt8(ascii: "N"), UInt8(ascii: "I"):
                continue
            default:
                return false
            }
        }
        return index == range.upperBound
    }

    /// An OSC string starting at `start`: where its NUL is, and where it ends after its padding to a multiple of 4 from
    /// the element's start. Nil when it has no NUL, its padding runs past the end, or a padding byte isn't a NUL.
    private static func paddedString(_ bytes: [UInt8], from start: Int, in range: Range<Int>) -> (nul: Int, end: Int)? {
        guard start < range.upperBound, let nul = bytes[start..<range.upperBound].firstIndex(of: 0) else { return nil }
        let end = range.lowerBound + (nul - range.lowerBound + 4) / 4 * 4
        guard end <= range.upperBound, bytes[nul..<end].allSatisfy({ $0 == 0 }) else { return nil }
        return (nul, end)
    }

    /// The big-endian 32-bit word at `index`.
    private static func word(_ bytes: [UInt8], at index: Int) -> UInt32 {
        bytes[index..<(index + 4)].reduce(0) { $0 << 8 | UInt32($1) }
    }

    /// Whether a byte can be in an OSC type-tag string after its comma: a letter, or an array bracket.
    private static func isTypeTag(_ byte: UInt8) -> Bool {
        (0x41...0x5a).contains(byte) || (0x61...0x7a).contains(byte) || byte == UInt8(ascii: "[") || byte == UInt8(ascii: "]")
    }

    /// Each known address as binary: an IPv4 address in network and in little-endian byte order, an IPv6 address as
    /// its 16 bytes. All-zero and other-sized addresses are skipped.
    static func binaryMatches(_ bytes: [UInt8], addresses: [[UInt8]]) -> [Redaction] {
        var patterns: [[UInt8]] = []
        for address in addresses where (address.count == 4 || address.count == 16) && address.contains(where: { $0 != 0 }) {
            patterns.append(address)
            if address.count == 4 { patterns.append(address.reversed()) }
        }
        var matches: [Redaction] = []
        for pattern in Set(patterns) {
            var start = 0
            while let found = firstIndex(of: pattern, in: bytes, from: start) {
                matches.append(Redaction(offset: found, length: pattern.count, kind: .knownAddressBinary))
                start = found + pattern.count
            }
        }
        return matches
    }

    // MARK: Helpers

    /// The OSC address at the front of the bytes, when they start like an OSC message: printable ASCII without spaces,
    /// up to a NUL within the first 256 bytes, not a bundle. Nil otherwise.
    static func oscAddress(at bytes: [UInt8]) -> String? {
        guard let end = bytes.prefix(256).firstIndex(of: 0), end > 0 else { return nil }
        let address = bytes[..<end]
        guard address.allSatisfy({ (0x21...0x7e).contains($0) }), address.first != UInt8(ascii: "#") else { return nil }
        return String(decoding: address, as: UTF8.self)
    }

    /// The most bytes read for an OSC address: 32 KiB, the largest OSC packet the raw decoders read.
    static let maxOSCAddressBytes = 32 * 1024

    /// Whether the bytes hold a denied OSC address at their front, read up to the first NUL within `maxOSCAddressBytes`
    /// and decoded with invalid UTF-8 replaced, so an address that isn't ASCII, or is long, is checked too:
    /// - Starting with `/`: always read as an address, and true when no NUL ends it, since it can't be checked.
    /// - Without a slash (`-prefs/…`, `node`): read as an address only when an OSC type-tag string (a comma) follows its
    ///   zero padding, so a text line that merely holds a NUL is kept.
    /// - A bundle (`#`) is left to the bundle check.
    static func oscAddressIsDeniedOrUnreadable(_ bytes: [UInt8]) -> Bool {
        guard let first = bytes.first, first != UInt8(ascii: "#") else { return false }
        let nul = bytes.prefix(maxOSCAddressBytes).firstIndex(of: 0)
        if first != UInt8(ascii: "/") {
            guard let nul, nul > 0 else { return false }
            let tags = (nul + 4) / 4 * 4
            guard tags < bytes.count, bytes[tags] == UInt8(ascii: ","), bytes[nul..<tags].allSatisfy({ $0 == 0 }) else { return false }
        }
        guard let nul else { return true }
        return PrivacyDenylist.isDenied(oscAddress: String(decoding: bytes[..<nul], as: UTF8.self))
    }

    private static func firstIndex(of pattern: [UInt8], in bytes: [UInt8], from start: Int) -> Int? {
        guard !pattern.isEmpty, start >= 0, bytes.count - start >= pattern.count else { return nil }
        for index in start...(bytes.count - pattern.count) where bytes[index] == pattern[0] {
            if bytes[index..<(index + pattern.count)].elementsEqual(pattern) { return index }
        }
        return nil
    }

    private static func lowercased(_ byte: UInt8) -> UInt8 { (0x41...0x5a).contains(byte) ? byte + 0x20 : byte }

    private static func isAlphanumeric(_ byte: UInt8) -> Bool {
        isDigit(byte) || (0x41...0x5a).contains(byte) || (0x61...0x7a).contains(byte)
    }

    private static func isLineEnd(_ byte: UInt8) -> Bool { byte == 10 || byte == 13 || byte == 0 }
}
