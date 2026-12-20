import Foundation
import OSC
import Testing

@testable import MixerDiagnostics

/// The tolerant decoders behind the report's decoded view (#71). Pure, and they never drive behavior: whatever bytes
/// come back, a decoder returns a view or says it can't, and never crashes.
@Suite("Raw decoders")
struct RawDecodersTests {
    // MARK: OSC builders

    static func padded(_ text: String) -> [UInt8] {
        var bytes = Array(text.utf8) + [0]
        while bytes.count % 4 != 0 { bytes.append(0) }
        return bytes
    }

    static func be32(_ value: UInt32) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }

    static func be64(_ value: UInt64) -> [UInt8] { [56, 48, 40, 32, 24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }

    static func bundle(_ elements: [[UInt8]]) -> [UInt8] {
        var bytes = padded("#bundle") + be64(1)
        for element in elements {
            bytes += be32(UInt32(element.count))
            bytes += element
        }
        return bytes
    }

    static let simple = OSCMessage("/ch/01/mix/on", [.int(1)]).encoded()

    // MARK: OSC

    @Test("An X32 node reply, with no leading slash, decodes")
    func nodeWithoutSlash() throws {
        let bytes = Self.padded("node") + Self.padded(",s") + Self.padded("/ch/01/config \"Kick\" 1 RD 1")
        let messages = try RawOSCDecoder.decode(bytes)
        #expect(messages == [DecodedOSCMessage(address: "node", arguments: [.init(type: "s", value: "/ch/01/config \"Kick\" 1 RD 1")])])
    }

    @Test("i, f and s decode as the OSC module encodes them")
    func basicTypes() throws {
        let bytes = OSCMessage("/a", [.int(-5), .float(0.75), "text"]).encoded()
        #expect(try RawOSCDecoder.decode(bytes) == [DecodedOSCMessage(address: "/a", arguments: [
            .init(type: "i", value: "-5"), .init(type: "f", value: "0.75"), .init(type: "s", value: "text"),
        ])])
    }

    @Test("Blobs, 64-bit ints, doubles and the argument-less T, F, N and I decode")
    func moreTypes() throws {
        var bytes = Self.padded("/b") + Self.padded(",bhdTFNI")
        bytes += Self.be32(5) + [1, 2, 3, 4, 5, 0, 0, 0]
        bytes += Self.be64(UInt64(bitPattern: -9_000_000_000))
        bytes += Self.be64((0.1 as Double).bitPattern)
        let message = try #require(try RawOSCDecoder.decode(bytes).first)
        #expect(message.arguments == [
            .init(type: "b", value: "AQIDBAU="), .init(type: "h", value: "-9000000000"),
            .init(type: "d", value: "0.10000000000000001"),
            .init(type: "T", value: nil), .init(type: "F", value: nil), .init(type: "N", value: nil), .init(type: "I", value: nil),
        ])
    }

    @Test("A message with no type tag string has no arguments")
    func noTypeTags() throws {
        #expect(try RawOSCDecoder.decode(Self.padded("/xremote")) == [DecodedOSCMessage(address: "/xremote", arguments: [])])
    }

    @Test("Non-finite floats come out as strings, so JSON encoding never throws")
    func nonFinite() throws {
        var bytes = Self.padded("/n") + Self.padded(",fffdd")
        bytes += Self.be32(Float.infinity.bitPattern) + Self.be32((-Float.infinity).bitPattern) + Self.be32(Float.nan.bitPattern)
        bytes += Self.be64(Double.infinity.bitPattern) + Self.be64(Double.nan.bitPattern)
        let messages = try RawOSCDecoder.decode(bytes)
        #expect(messages.first?.arguments.map(\.value) == ["inf", "-inf", "nan", "inf", "nan"])
        let view = DecodedView.osc(messages)
        let json = try JSONEncoder().encode(view)
        #expect(try JSONDecoder().decode(DecodedView.self, from: json) == view)
    }

    @Test("Bundles nested to depth 2 decode; depth 3 is refused (a bare message is depth 0, a bundle depth 1)")
    func nesting() throws {
        let depth1 = Self.bundle([Self.simple, Self.simple])
        #expect(try RawOSCDecoder.decode(depth1).count == 2)
        let depth2 = Self.bundle([Self.simple, Self.bundle([Self.simple])])
        #expect(try RawOSCDecoder.decode(depth2).count == 2)
        let depth3 = Self.bundle([Self.bundle([Self.bundle([Self.simple])])])
        #expect(throws: RawDecodeError.tooDeep) { try RawOSCDecoder.decode(depth3) }
    }

    @Test("More than 32 KiB is refused")
    func tooLarge() {
        let bytes = Self.padded("/big") + Self.padded(",b") + Self.be32(40_000) + [UInt8](repeating: 1, count: 40_000)
        #expect(throws: RawDecodeError.tooLarge) { try RawOSCDecoder.decode(bytes) }
    }

    @Test("Truncated input fails with an error, at every length")
    func truncated() {
        var full = Self.padded("/t") + Self.padded(",isbhd") + Self.be32(7) + Self.padded("abc")
        full += Self.be32(3) + [1, 2, 3, 0] + Self.be64(1) + Self.be64(2)
        // Cut after the address alone (4 bytes) is a whole message with no arguments, as OSC allows.
        for length in 0..<full.count where length != 4 {
            #expect(throws: RawDecodeError.self) { try RawOSCDecoder.decode(Array(full.prefix(length))) }
        }
        #expect(throws: Never.self) { try RawOSCDecoder.decode(full) }
    }

    @Test("A bundle element with a negative, oversized or zero size is refused")
    func badBundleSizes() {
        for size: UInt32 in [0xFFFF_FFFF, 0x7FFF_FFFF, 0, 3] {
            let bytes = Self.padded("#bundle") + Self.be64(1) + Self.be32(size) + Self.simple
            #expect(throws: RawDecodeError.self, "\(size)") { try RawOSCDecoder.decode(bytes) }
        }
    }

    @Test("A blob with a negative or oversized size is refused")
    func badBlobSizes() {
        for size: UInt32 in [0xFFFF_FFFF, 0x7FFF_FFFF, 100] {
            let bytes = Self.padded("/b") + Self.padded(",b") + Self.be32(size) + [1, 2, 3, 4]
            #expect(throws: RawDecodeError.self, "\(size)") { try RawOSCDecoder.decode(bytes) }
        }
    }

    @Test("An unknown type tag is refused, since its size can't be known")
    func unknownTag() {
        #expect(throws: RawDecodeError.self) { try RawOSCDecoder.decode(Self.padded("/u") + Self.padded(",q") + Self.be32(1)) }
    }

    @Test("Bytes from a Data slice decode the same as an array")
    func dataSlice() throws {
        let data = Data([9, 9, 9, 9] + Self.simple)
        let slice = data[4...]
        #expect(try RawOSCDecoder.decode(slice) == RawOSCDecoder.decode(Self.simple))
    }

    // MARK: Text lines and MIDI

    @Test("Yamaha RCP replies decode as lines")
    func rcpLines() {
        let text = "OK devinfo productname \"TF5\"\r\nNOTIFY set MIXER:Current/InCh/Fader/Level 0 0 -1000\n\nOK devinfo version \"V4.10\"\n"
        #expect(RawDecoders.decode(Array(text.utf8), as: .rcpLines) == .lines([
            "OK devinfo productname \"TF5\"", "NOTIFY set MIXER:Current/InCh/Fader/Level 0 0 -1000", "OK devinfo version \"V4.10\"",
        ]))
        #expect(RawDecoders.decode(Array("hello there\n".utf8), as: .rcpLines) == .undecodable("noRCPLines"))
        #expect(RawDecoders.decode([0xff, 0xfe, 0x0a], as: .rcpLines) == .undecodable("notUTF8"))
    }

    @Test("Soundcraft Ui SETD and SETS lines decode as key and value pairs")
    func uiLines() {
        let text = "3:::SETD^i.0.mix^0.5\n3:::SETS^i.0.name^Kick\nSETD^m.mix^1\n3:::RTA^AAAA\n"
        #expect(RawDecoders.decode(Array(text.utf8), as: .uiLines) == .keyValues([
            DecodedPair(key: "i.0.mix", value: "0.5"), DecodedPair(key: "i.0.name", value: "Kick"), DecodedPair(key: "m.mix", value: "1"),
        ]))
        #expect(RawDecoders.decode(Array("3:::ALIVE\n".utf8), as: .uiLines) == .lines(["3:::ALIVE"]))
    }

    @Test("MIDI control changes 99, 98, 6 and 38 group into an NRPN")
    func midiNRPN() {
        let bytes: [UInt8] = [0xB0, 0x63, 0x40, 0xB0, 0x62, 0x00, 0xB0, 0x06, 0x7F, 0xB0, 0x26, 0x01, 0x91, 0x3C, 0x64]
        #expect(RawDecoders.decode(bytes, as: .midi) == .midi([
            DecodedMIDI(kind: "nrpn", channel: 1, parameter: 0x2000, value: 0x7F * 128 + 1, hex: "B0 63 40 B0 62 00 B0 06 7F B0 26 01"),
            DecodedMIDI(kind: "noteOn", channel: 2, parameter: 0x3C, value: 0x64, hex: "91 3C 64"),
        ]))
    }

    @Test("An NRPN without its data LSB, running status and a SysEx decode")
    func midiVariants() {
        let bytes: [UInt8] = [0xB2, 0x63, 0x01, 0x62, 0x02, 0x06, 0x03, 0xF0, 0x00, 0x00, 0x1A, 0xF7, 0xC0, 0x05]
        #expect(RawDecoders.decode(bytes, as: .midi) == .midi([
            DecodedMIDI(kind: "nrpn", channel: 3, parameter: 1 * 128 + 2, value: 3, hex: "B2 63 01 62 02 06 03"),
            DecodedMIDI(kind: "sysex", channel: nil, parameter: nil, value: nil, hex: "F0 00 00 1A F7"),
            DecodedMIDI(kind: "programChange", channel: 1, parameter: nil, value: 5, hex: "C0 05"),
        ]))
    }

    @Test("A MIDI message cut short, or data with no status, is kept as bytes, not dropped")
    func midiTruncated() {
        #expect(RawDecoders.decode([0x05, 0x90, 0x3C], as: .midi) == .midi([
            DecodedMIDI(kind: "data", channel: nil, parameter: nil, value: nil, hex: "05"),
            DecodedMIDI(kind: "truncated", channel: nil, parameter: nil, value: nil, hex: "90 3C"),
        ]))
    }

    // MARK: The view

    @Test("The view encodes with a kind key, and every case round-trips")
    func viewCoding() throws {
        let views: [DecodedView] = [
            .osc([DecodedOSCMessage(address: "/a", arguments: [.init(type: "T", value: nil)])]),
            .lines(["OK"]), .keyValues([DecodedPair(key: "k", value: "v")]),
            .midi([DecodedMIDI(kind: "cc", channel: 1, parameter: 7, value: 100, hex: "B0 07 64")]), .undecodable("truncated"),
        ]
        for view in views {
            let data = try JSONEncoder().encode(view)
            let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(object["kind"] is String)
            #expect(try JSONDecoder().decode(DecodedView.self, from: data) == view)
        }
        let undecodable = try JSONEncoder().encode(DecodedView.undecodable("truncated"))
        #expect(String(decoding: undecodable, as: UTF8.self).contains("\"kind\":\"undecodable\""))
    }

    @Test("A view of a kind this version doesn't know decodes as undecodable, so a newer report still reads")
    func unknownKind() throws {
        let view = try JSONDecoder().decode(DecodedView.self, from: Data("{\"kind\":\"sysexDump\",\"x\":1}".utf8))
        #expect(view == .undecodable("unknownKind:sysexDump"))
    }

    // MARK: With the redactor

    @Test("The decoded view comes from the redacted bytes: no original address survives in it")
    func decodedFromRedacted() throws {
        let bytes = OSCMessage("/xinfo", ["192.168.1.146", "Studio", "XR18", "1.22"]).encoded()
        let raw = Redactor.capture(bytes, context: RedactionContext(networkNames: ["Studio"]), decodeAs: .osc)
        let json = String(decoding: try JSONEncoder().encode(raw), as: UTF8.self)
        #expect(!json.contains("192.168") && !json.contains("Studio"))
        #expect(raw.decoded == .osc([DecodedOSCMessage(address: "/xinfo", arguments: [
            .init(type: "s", value: "xxx.xxx.x.xxx"), .init(type: "s", value: "xxxxxx"),
            .init(type: "s", value: "XR18"), .init(type: "s", value: "1.22"),
        ])]))
    }

    @Test("Masking keeps OSC decodable when a blob size or an int's last byte is a digit before address-like text")
    func maskingKeepsFraming() throws {
        let blob = { (text: String, size: Int) -> [UInt8] in
            let data = Array((text + String(repeating: "z", count: size - text.utf8.count)).utf8)
            return Self.padded("/mc/raw") + Self.padded(",b") + Self.be32(UInt32(size)) + data + [UInt8](repeating: 0, count: (4 - size % 4) % 4)
        }
        let base64 = { (text: String, size: Int) in Data((text + String(repeating: "z", count: size - text.utf8.count)).utf8).base64EncodedString() }
        let cases: [(bytes: [UInt8], expected: [DecodedOSCArgument])] = [
            // Size 49 is "1", and size 53 is "5".
            (blob("92.168.1.5 is the mixer", 49), [DecodedOSCArgument(type: "b", value: base64("xx.xxx.x.x is the mixer", 49))]),
            (blob("1:2:3:4:5:6:7:8 host", 53), [DecodedOSCArgument(type: "b", value: base64("x:x:x:x:x:x:x:x host", 53))]),
            (Self.padded("/mc/raw") + Self.padded(",is") + Self.be32(49) + Self.padded("92.168.1.5"),
             [DecodedOSCArgument(type: "i", value: "49"), DecodedOSCArgument(type: "s", value: "xx.xxx.x.x")]),
            (Self.bundle([blob("92.168.1.5 is the mixer", 49)]),
             [DecodedOSCArgument(type: "b", value: base64("xx.xxx.x.x is the mixer", 49))]),
        ]
        for (bytes, expected) in cases {
            #expect(try RawOSCDecoder.decode(bytes).count == 1)
            let masked = Redactor.redact(bytes, context: .none).bytes
            #expect(try RawOSCDecoder.decode(masked) == [DecodedOSCMessage(address: "/mc/raw", arguments: expected)])
        }
    }

    @Test("A dropped capture has no decoded view")
    func droppedHasNoView() {
        let raw = Redactor.capture(OSCMessage("/-prefs/name", ["home"]).encoded(), context: .none, decodeAs: .osc)
        #expect(raw.droppedForPrivacy && raw.decoded == nil)
    }

    @Test("A bundle holding a denied address is dropped whole, as is a bundle that can't be read")
    func deniedInBundle() {
        let allowed = OSCMessage("/ch/01/mix/on", [.int(1)]).encoded()
        let denied = OSCMessage("/-prefs/ip/addr/0", [.int(192)]).encoded()
        #expect(Redactor.capture(Self.bundle([allowed, denied]), context: .none).droppedForPrivacy)
        #expect(!Redactor.capture(Self.bundle([allowed]), context: .none).droppedForPrivacy)
        #expect(Redactor.capture(Array(Self.bundle([allowed]).dropLast(3)), context: .none).droppedForPrivacy)
    }

    @Test("An X32 node reply is checked by the path inside it: a denied path is dropped, an allowed one kept")
    func nodeReplyPath() {
        func node(_ text: String) -> [UInt8] { Self.padded("node") + Self.padded(",s") + Self.padded(text) }
        #expect(Redactor.capture(node("/-prefs/ip/addr 192 168 1 62"), context: .none).droppedForPrivacy)
        #expect(Redactor.capture(node("-prefs/name \"Studio\""), context: .none).droppedForPrivacy)
        #expect(Redactor.capture(node("/config/mask 1"), context: .none).droppedForPrivacy)
        #expect(!Redactor.capture(node("/ch/01/config \"Kick\" 1 RD 1"), context: .none).droppedForPrivacy)
        // A node reply that can't be read to check is dropped.
        #expect(Redactor.capture(Self.padded("node") + Self.padded(",s"), context: .none).droppedForPrivacy)
        // Inside a bundle too.
        #expect(Redactor.capture(Self.bundle([node("/-prefs/ip/addr 192 168 1 62")]), context: .none).droppedForPrivacy)
    }

    // MARK: Fuzz

    /// SplitMix64: a seeded generator, so the fuzz run is the same every time.
    struct SplitMix64: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    @Test("10,000 random and mutated inputs never crash a decoder or the redactor, and OSC still decodes after masking")
    func fuzz() throws {
        var generator = SplitMix64(state: 0x5EED_0071)
        var blob = Self.padded("/f") + Self.padded(",ibsfhdTF") + Self.be32(1) + Self.be32(4) + [1, 2, 3, 4]
        blob += Self.padded("str") + Self.be32(0) + Self.be64(5) + Self.be64(6)
        // An int of 49 ("1") and a blob of size 49, each before address-like text.
        var addressAfterDigit: [UInt8] = Self.padded("/mc") + Self.padded(",isb") + Self.be32(49) + Self.padded("92.168.1.5")
        addressAfterDigit += Self.be32(49) + Array("92.168.1.5 and 1:2:3:4:5:6:7:8 are the mixer's addresses, fine".prefix(49).utf8)
        addressAfterDigit += [0, 0, 0]
        let seeds: [[UInt8]] = [
            Self.simple, blob, Self.bundle([Self.simple, Self.bundle([blob])]),
            Self.padded("node") + Self.padded(",s") + Self.padded("/ch/01/config \"A\" 1 RD 1"),
            Array("WING,192.168.1.71,PGM,ngc-full,S1,3.0\nSETD^i.0.mix^0.5\nOK devinfo version \"V4\"\n".utf8),
            [0xB0, 0x63, 0x40, 0xB0, 0x62, 0x00, 0xB0, 0x06, 0x7F, 0xF0, 0x01, 0xF7],
            addressAfterDigit,
        ]
        let context = RedactionContext(knownAddresses: [[192, 168, 1, 71]], networkNames: ["PGM"])
        var broken: [[UInt8]] = []
        for round in 0..<10_000 {
            var bytes: [UInt8]
            if round % 2 == 0 {
                bytes = (0..<Int.random(in: 0...96, using: &generator)).map { _ in UInt8.random(in: 0...255, using: &generator) }
            } else {
                bytes = seeds[Int.random(in: 0..<seeds.count, using: &generator)]
                for _ in 0..<Int.random(in: 1...4, using: &generator) where !bytes.isEmpty {
                    let index = Int.random(in: 0..<bytes.count, using: &generator)
                    switch Int.random(in: 0..<3, using: &generator) {
                    case 0: bytes[index] = UInt8.random(in: 0...255, using: &generator)
                    case 1: bytes.removeSubrange(index...)
                    default: bytes.insert(UInt8.random(in: 0...255, using: &generator), at: index)
                    }
                }
            }
            for format in RawFormat.allCases {
                _ = RawDecoders.decode(bytes, as: format)
            }
            let raw = Redactor.capture(bytes, context: context, limit: 64, decodeAs: .osc)
            #expect(raw.bytes.count == raw.length)
            _ = try JSONEncoder().encode(raw)
            // Well-formed OSC (it reads to its end, with NUL padding, as the redactor checks) that decodes before
            // masking decodes after, with the same argument types, numbers and blob sizes. OSC the decoder only
            // tolerates, with stray bytes at the end or in the padding, is read as text, which leans toward masking.
            // Known addresses are left out: zeroing one inside a string would end the string early.
            if !Redactor.oscStructureRanges(bytes).isEmpty, let before = try? RawOSCDecoder.decode(bytes) {
                let masked = Redactor.redact(bytes, context: RedactionContext(networkNames: ["PGM"])).bytes
                let after = try? RawOSCDecoder.decode(masked)
                if after.map(Self.shape) != Self.shape(before) { broken.append(bytes) }
            }
        }
        #expect(broken.isEmpty, "\(broken.count) inputs no longer decode the same after masking, first: \(broken.prefix(3))")
    }

    /// What masking must not change in decoded OSC: each argument's type, the value of a number, and a blob's size.
    static func shape(_ messages: [DecodedOSCMessage]) -> [[String]] {
        messages.map { message in
            message.arguments.map { argument in
                switch argument.type {
                case "i", "f", "h", "t", "d": "\(argument.type)=\(argument.value ?? "")"
                case "b": "b=\(Data(base64Encoded: argument.value ?? "")?.count ?? -1)"
                default: argument.type
                }
            }
        }
    }
}
