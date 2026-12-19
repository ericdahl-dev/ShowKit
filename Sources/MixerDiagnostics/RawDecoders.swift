import Foundation

// The tolerant decoders behind the report's decoded view (#71). The OSC module decodes only what the drivers need
// (`i`, `f` and `s`, a leading slash, no bundles) and drops anything else, so raw capture has its own decoders here.
// They are pure, they read only the redacted bytes, and they never drive behavior: whatever comes back, a decoder
// returns a view or says why it can't, and never crashes.

/// A human-readable view of raw bytes, beside the base64. Encoded with a `kind` key; a kind this version doesn't know
/// decodes as `undecodable`, so a report from a newer Mixer Check still reads.
public enum DecodedView: Sendable, Equatable, Codable {
    case osc([DecodedOSCMessage])
    case lines([String])
    case keyValues([DecodedPair])
    case midi([DecodedMIDI])
    /// The bytes couldn't be decoded as their format; the reason is a stable code such as "truncated".
    case undecodable(String)

    private enum CodingKeys: String, CodingKey {
        case kind, messages, lines, pairs, reason
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "osc": self = .osc(try container.decode([DecodedOSCMessage].self, forKey: .messages))
        case "lines": self = .lines(try container.decode([String].self, forKey: .lines))
        case "keyValues": self = .keyValues(try container.decode([DecodedPair].self, forKey: .pairs))
        case "midi": self = .midi(try container.decode([DecodedMIDI].self, forKey: .messages))
        case "undecodable": self = .undecodable(try container.decode(String.self, forKey: .reason))
        default: self = .undecodable("unknownKind:\(kind)")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .osc(let messages):
            try container.encode("osc", forKey: .kind)
            try container.encode(messages, forKey: .messages)
        case .lines(let lines):
            try container.encode("lines", forKey: .kind)
            try container.encode(lines, forKey: .lines)
        case .keyValues(let pairs):
            try container.encode("keyValues", forKey: .kind)
            try container.encode(pairs, forKey: .pairs)
        case .midi(let messages):
            try container.encode("midi", forKey: .kind)
            try container.encode(messages, forKey: .messages)
        case .undecodable(let reason):
            try container.encode("undecodable", forKey: .kind)
            try container.encode(reason, forKey: .reason)
        }
    }
}

/// One OSC message. Bundles are flattened into their messages, in order.
public struct DecodedOSCMessage: Sendable, Equatable, Codable {
    /// The address as sent, with or without a leading slash (X32 `/node` replies have none).
    public var address: String
    public var arguments: [DecodedOSCArgument]

    public init(address: String, arguments: [DecodedOSCArgument]) {
        self.address = address
        self.arguments = arguments
    }
}

/// One OSC argument: its type tag and its value as text. Numbers are text so JSON encoding never throws on a
/// non-finite float ("inf", "-inf", "nan"); a blob is base64; `T`, `F`, `N` and `I` have no value.
public struct DecodedOSCArgument: Sendable, Equatable, Codable {
    public var type: String
    public var value: String?

    public init(type: String, value: String?) {
        self.type = type
        self.value = value
    }
}

/// One key and value, such as a Soundcraft Ui `SETD^i.0.mix^0.5` line's.
public struct DecodedPair: Sendable, Equatable, Codable {
    public var key: String
    public var value: String

    public init(key: String, value: String) {
        self.key = key
        self.value = value
    }
}

/// One MIDI message, or an NRPN made of the control changes 99, 98, 6 and (optionally) 38.
public struct DecodedMIDI: Sendable, Equatable, Codable {
    /// "nrpn", "cc", "noteOn", "noteOff", "polyPressure", "programChange", "channelPressure", "pitchBend", "sysex",
    /// "system", "realtime", "data" (a data byte with no status before it) or "truncated" (cut short).
    public var kind: String
    /// The MIDI channel, 1 to 16; nil for system messages.
    public var channel: Int?
    /// The NRPN parameter (14 bits), the controller, or the note.
    public var parameter: Int?
    /// The NRPN value (14 bits with the data LSB, 7 without), the controller's value, the velocity, the program or the
    /// pressure; the pitch bend's 14 bits.
    public var value: Int?
    /// The message's bytes, as hex pairs.
    public var hex: String

    public init(kind: String, channel: Int?, parameter: Int?, value: Int?, hex: String) {
        self.kind = kind
        self.channel = channel
        self.parameter = parameter
        self.value = value
        self.hex = hex
    }
}

/// How raw bytes are laid out, so the right decoder reads them. Chosen by the probe that received them.
public enum RawFormat: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    /// OSC messages and bundles: X Air, X32 and WING.
    case osc
    /// Yamaha RCP text lines.
    case rcpLines
    /// Soundcraft Ui text lines.
    case uiLines
    /// A MIDI byte stream: Allen & Heath.
    case midi
}

/// Why bytes couldn't be decoded.
public enum RawDecodeError: Error, Sendable, Equatable {
    case truncated
    case malformed(String)
    /// More than `RawOSCDecoder.maxBytes`.
    case tooLarge
    /// Bundles nested deeper than `RawOSCDecoder.maxDepth`.
    case tooDeep

    /// A stable code for the report.
    public var code: String {
        switch self {
        case .truncated: "truncated"
        case .malformed: "malformed"
        case .tooLarge: "tooLarge"
        case .tooDeep: "tooDeep"
        }
    }
}

/// The decoders, by format.
public enum RawDecoders {
    /// The view of `bytes` as `format`, or `undecodable` with the reason.
    public static func decode(_ bytes: [UInt8], as format: RawFormat) -> DecodedView {
        switch format {
        case .osc:
            do {
                return .osc(try RawOSCDecoder.decode(bytes))
            } catch {
                return .undecodable(error.code)
            }
        case .rcpLines:
            guard let lines = textLines(bytes) else { return .undecodable("notUTF8") }
            let replies = ["OK", "OKm", "NOTIFY", "ERROR"]
            let isRCP = lines.contains { line in
                replies.contains { line == $0 || line.hasPrefix($0 + " ") }
            }
            return isRCP ? .lines(lines) : .undecodable("noRCPLines")
        case .uiLines:
            guard let lines = textLines(bytes) else { return .undecodable("notUTF8") }
            let pairs = lines.compactMap(uiPair)
            if !pairs.isEmpty { return .keyValues(pairs) }
            return lines.isEmpty ? .undecodable("empty") : .lines(lines)
        case .midi:
            let messages = MIDIDecoder.decode(bytes)
            return messages.isEmpty ? .undecodable("empty") : .midi(messages)
        }
    }

    /// The non-empty lines of UTF-8 text, without their line ends; nil when the bytes aren't UTF-8.
    static func textLines(_ bytes: [UInt8]) -> [String]? {
        guard let text = String(validating: bytes, as: UTF8.self) else { return nil }
        return text.split(whereSeparator: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }).map(String.init).filter { !$0.isEmpty }
    }

    /// A Soundcraft Ui `SETD^key^value` or `SETS^key^value` line, after any socket.io `3:::` prefix.
    static func uiPair(_ line: String) -> DecodedPair? {
        var line = Substring(line)
        if line.hasPrefix("3:::") { line = line.dropFirst(4) }
        guard line.hasPrefix("SETD^") || line.hasPrefix("SETS^") else { return nil }
        let rest = line.dropFirst(5)
        guard let caret = rest.firstIndex(of: "^") else { return nil }
        return DecodedPair(key: String(rest[..<caret]), value: String(rest[rest.index(after: caret)...]))
    }
}

/// OSC, read tolerantly: an address with or without a leading slash, the types `i f s S b h d t T F N I`, and bundles
/// nested to `maxDepth`. Strings are read as UTF-8, with invalid bytes replaced.
public enum RawOSCDecoder {
    /// The most bytes it reads: 32 KiB.
    public static let maxBytes = 32 * 1024
    /// How deep bundles may nest: a bare message is depth 0, a bundle depth 1, a bundle inside it depth 2.
    public static let maxDepth = 2

    /// The messages in an OSC packet, in order, with bundles flattened.
    public static func decode(_ bytes: some Sequence<UInt8>) throws(RawDecodeError) -> [DecodedOSCMessage] {
        // Copied into an array first: a Data slice doesn't start at index 0.
        let bytes = Array(bytes)
        guard bytes.count <= maxBytes else { throw .tooLarge }
        var messages: [DecodedOSCMessage] = []
        try element(bytes, depth: 0, into: &messages)
        return messages
    }

    private static let bundleHeader = Array("#bundle".utf8) + [0]

    private static func element(_ bytes: [UInt8], depth: Int, into messages: inout [DecodedOSCMessage]) throws(RawDecodeError) {
        guard !bytes.isEmpty else { throw .truncated }
        if bytes.starts(with: bundleHeader) {
            guard depth < maxDepth else { throw .tooDeep }
            var reader = Reader(bytes)
            reader.index = bundleHeader.count
            _ = try reader.uint64() // The time tag.
            while !reader.isAtEnd {
                let size = Int(Int32(bitPattern: try reader.uint32()))
                guard size > 0 else { throw .malformed("bundle element size \(size)") }
                let element = try reader.take(size)
                try self.element(element, depth: depth + 1, into: &messages)
            }
        } else {
            messages.append(try message(bytes))
        }
    }

    private static func message(_ bytes: [UInt8]) throws(RawDecodeError) -> DecodedOSCMessage {
        var reader = Reader(bytes)
        let address = try reader.string()
        guard !address.isEmpty else { throw .malformed("empty address") }
        guard !reader.isAtEnd else { return DecodedOSCMessage(address: address, arguments: []) }
        let tags = try reader.string()
        guard tags.hasPrefix(",") else { throw .malformed("missing type tag") }
        var arguments: [DecodedOSCArgument] = []
        for tag in tags.dropFirst() {
            let type = String(tag)
            switch tag {
            case "i": arguments.append(DecodedOSCArgument(type: type, value: String(Int32(bitPattern: try reader.uint32()))))
            case "f": arguments.append(DecodedOSCArgument(type: type, value: number(Double(Float(bitPattern: try reader.uint32())), digits: 9)))
            case "s", "S": arguments.append(DecodedOSCArgument(type: type, value: try reader.string()))
            case "b":
                let size = Int(Int32(bitPattern: try reader.uint32()))
                guard size >= 0 else { throw .malformed("blob size \(size)") }
                let blob = try reader.take(size)
                try reader.skipPadding(after: size)
                arguments.append(DecodedOSCArgument(type: type, value: Data(blob).base64EncodedString()))
            case "h": arguments.append(DecodedOSCArgument(type: type, value: String(Int64(bitPattern: try reader.uint64()))))
            case "t": arguments.append(DecodedOSCArgument(type: type, value: String(try reader.uint64())))
            case "d": arguments.append(DecodedOSCArgument(type: type, value: number(Double(bitPattern: try reader.uint64()), digits: 17)))
            case "T", "F", "N", "I": arguments.append(DecodedOSCArgument(type: type, value: nil))
            default: throw .malformed("unsupported type tag \(tag)")
            }
        }
        return DecodedOSCMessage(address: address, arguments: arguments)
    }

    /// A number as text: "%.9g" for a float, "%.17g" for a double, and "inf", "-inf" or "nan" when not finite.
    static func number(_ value: Double, digits: Int) -> String {
        if value.isNaN { return "nan" }
        if value.isInfinite { return value < 0 ? "-inf" : "inf" }
        return String(format: "%.\(digits)g", value)
    }

    /// Reads big-endian values and padded strings, checking every length against what's left.
    private struct Reader {
        let bytes: [UInt8]
        var index = 0

        init(_ bytes: [UInt8]) { self.bytes = bytes }

        var isAtEnd: Bool { index >= bytes.count }

        mutating func take(_ count: Int) throws(RawDecodeError) -> [UInt8] {
            guard count >= 0, count <= bytes.count - index else { throw .truncated }
            defer { index += count }
            return Array(bytes[index..<(index + count)])
        }

        mutating func uint32() throws(RawDecodeError) -> UInt32 {
            try take(4).reduce(0) { $0 << 8 | UInt32($1) }
        }

        mutating func uint64() throws(RawDecodeError) -> UInt64 {
            try take(8).reduce(0) { $0 << 8 | UInt64($1) }
        }

        /// A NUL-terminated string padded to 4 bytes; the padding must be there.
        mutating func string() throws(RawDecodeError) -> String {
            guard let end = bytes[index...].firstIndex(of: 0) else { throw .truncated }
            let text = String(decoding: bytes[index..<end], as: UTF8.self)
            let length = end - index + 1
            index = end + 1
            try skipPadding(after: length)
            return text
        }

        mutating func skipPadding(after length: Int) throws(RawDecodeError) {
            let padding = (4 - length % 4) % 4
            _ = try take(padding)
        }
    }
}

/// A MIDI byte stream, as Allen & Heath mixers send it: channel messages (with running status), SysEx and system
/// messages, with control changes 99, 98, 6 and 38 on one channel grouped into an NRPN.
enum MIDIDecoder {
    struct Message {
        var status: UInt8?
        var data: [UInt8]
        var bytes: [UInt8]
        var kind: String?
    }

    static func decode(_ bytes: [UInt8]) -> [DecodedMIDI] {
        group(split(bytes))
    }

    /// The bytes split into messages. A data byte with no status is "data"; a message cut short is "truncated".
    static func split(_ bytes: [UInt8]) -> [Message] {
        var messages: [Message] = []
        var running: UInt8?
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte >= 0xF8 {
                messages.append(Message(status: byte, data: [], bytes: [byte], kind: "realtime"))
                index += 1
                continue
            }
            if byte == 0xF0 {
                running = nil
                var end = index + 1
                while end < bytes.count, bytes[end] < 0x80 || bytes[end] >= 0xF8 { end += 1 }
                if end < bytes.count, bytes[end] == 0xF7 {
                    messages.append(Message(status: byte, data: [], bytes: Array(bytes[index...end]), kind: "sysex"))
                    index = end + 1
                } else {
                    messages.append(Message(status: byte, data: [], bytes: Array(bytes[index..<end]), kind: "truncated"))
                    index = end
                }
                continue
            }
            let status: UInt8
            var start = index
            if byte >= 0x80 {
                status = byte
                running = byte < 0xF0 ? byte : nil
                start = index + 1
            } else if let running {
                status = running
            } else {
                messages.append(Message(status: nil, data: [], bytes: [byte], kind: "data"))
                index += 1
                continue
            }
            let count = dataCount(status)
            var end = start
            while end < bytes.count, end - start < count, bytes[end] < 0x80 { end += 1 }
            let whole = Array(bytes[index..<end])
            if end - start < count {
                messages.append(Message(status: status, data: [], bytes: whole, kind: "truncated"))
            } else {
                messages.append(Message(status: status, data: Array(bytes[start..<end]), bytes: whole, kind: nil))
            }
            index = max(end, index + 1)
        }
        return messages
    }

    /// How many data bytes follow a status byte.
    static func dataCount(_ status: UInt8) -> Int {
        switch status & 0xF0 {
        case 0xC0, 0xD0: return 1
        case 0xF0:
            switch status {
            case 0xF1, 0xF3: return 1
            case 0xF2: return 2
            default: return 0
            }
        default: return 2
        }
    }

    /// The messages as the report shows them, with NRPN quads grouped.
    static func group(_ messages: [Message]) -> [DecodedMIDI] {
        var result: [DecodedMIDI] = []
        var index = 0
        while index < messages.count {
            if let nrpn = nrpn(messages, at: index) {
                result.append(nrpn.message)
                index += nrpn.count
            } else {
                result.append(view(messages[index]))
                index += 1
            }
        }
        return result
    }

    /// Control changes 99 (parameter MSB), 98 (LSB) and 6 (data MSB), then optionally 38 (data LSB), on one channel.
    private static func nrpn(_ messages: [Message], at index: Int) -> (message: DecodedMIDI, count: Int)? {
        func cc(_ offset: Int, _ controller: UInt8, channel: UInt8?) -> Message? {
            guard index + offset < messages.count else { return nil }
            let message = messages[index + offset]
            guard message.kind == nil, let status = message.status, status & 0xF0 == 0xB0, message.data.first == controller else { return nil }
            if let channel, status & 0x0F != channel { return nil }
            return message
        }
        guard let msb = cc(0, 0x63, channel: nil), let channel = msb.status.map({ $0 & 0x0F }),
              let lsb = cc(1, 0x62, channel: channel), let data = cc(2, 0x06, channel: channel) else { return nil }
        var parts = [msb, lsb, data]
        var value = Int(data.data[1])
        if let fine = cc(3, 0x26, channel: channel) {
            parts.append(fine)
            value = value << 7 | Int(fine.data[1])
        }
        let parameter = Int(msb.data[1]) << 7 | Int(lsb.data[1])
        return (DecodedMIDI(kind: "nrpn", channel: Int(channel) + 1, parameter: parameter, value: value,
                            hex: hex(parts.flatMap(\.bytes))), parts.count)
    }

    private static func view(_ message: Message) -> DecodedMIDI {
        let bytesHex = hex(message.bytes)
        if let kind = message.kind {
            return DecodedMIDI(kind: kind, channel: nil, parameter: nil, value: nil, hex: bytesHex)
        }
        guard let status = message.status else {
            return DecodedMIDI(kind: "data", channel: nil, parameter: nil, value: nil, hex: bytesHex)
        }
        let channel = Int(status & 0x0F) + 1
        let data = message.data.map(Int.init)
        switch status & 0xF0 {
        case 0x80: return DecodedMIDI(kind: "noteOff", channel: channel, parameter: data[0], value: data[1], hex: bytesHex)
        case 0x90: return DecodedMIDI(kind: "noteOn", channel: channel, parameter: data[0], value: data[1], hex: bytesHex)
        case 0xA0: return DecodedMIDI(kind: "polyPressure", channel: channel, parameter: data[0], value: data[1], hex: bytesHex)
        case 0xB0: return DecodedMIDI(kind: "cc", channel: channel, parameter: data[0], value: data[1], hex: bytesHex)
        case 0xC0: return DecodedMIDI(kind: "programChange", channel: channel, parameter: nil, value: data[0], hex: bytesHex)
        case 0xD0: return DecodedMIDI(kind: "channelPressure", channel: channel, parameter: nil, value: data[0], hex: bytesHex)
        case 0xE0: return DecodedMIDI(kind: "pitchBend", channel: channel, parameter: nil, value: data[1] << 7 | data[0], hex: bytesHex)
        default: return DecodedMIDI(kind: "system", channel: nil, parameter: nil, value: data.first, hex: bytesHex)
        }
    }

    static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }
}
