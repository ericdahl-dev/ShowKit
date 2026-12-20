import Foundation
import OSC
import Testing

@testable import MixerDiagnostics

/// The redactor (#71): the core privacy guarantee of Mixer Check's raw data. Every match is masked at the same length,
/// never re-encoded, so OSC padding, blob sizes and length prefixes stay valid.
@Suite("Redactor")
struct RedactorTests {
    static func redacted(_ text: String, _ context: RedactionContext = .none) -> String {
        String(decoding: Redactor.redact(Array(text.utf8), context: context).bytes, as: UTF8.self)
    }

    static func kinds(_ text: String, _ context: RedactionContext = .none) -> [RedactionKind] {
        Redactor.redact(Array(text.utf8), context: context).redactions.map(\.kind)
    }

    // MARK: IPv4 in text

    @Test("An IPv4 address is masked at the start, in the middle and at the end of a string")
    func ipv4Positions() {
        #expect(Self.redacted("192.168.1.146 is the mixer") == "xxx.xxx.x.xxx is the mixer")
        #expect(Self.redacted("mixer at 192.168.1.146 answered") == "mixer at xxx.xxx.x.xxx answered")
        #expect(Self.redacted("the mixer is 192.168.1.146") == "the mixer is xxx.xxx.x.xxx")
        #expect(Self.redacted("192.168.1.146") == "xxx.xxx.x.xxx")
    }

    @Test("A redaction records where the match is, how long it is and what it was")
    func ipv4Redaction() {
        let result = Redactor.redact(Array("at 10.0.0.5,".utf8), context: .none)
        #expect(result.redactions == [Redaction(offset: 3, length: 8, kind: .ipv4Text)])
        #expect(result.bytes.count == 12)
    }

    @Test("Letters may touch an IPv4 address; digits may not")
    func ipv4Neighbors() {
        #expect(Self.redacted("ip192.168.1.5x") == "ipxxx.xxx.x.xx")
        #expect(Self.redacted("1192.168.1.5") == "1192.168.1.5")
        #expect(Self.redacted(",192.168.1.5\0") == ",xxx.xxx.x.x\0")
    }

    @Test("An IPv4 address that ends a sentence is still masked, but a fifth dotted number is not an address")
    func ipv4TrailingDot() {
        #expect(Self.redacted("connected to 192.168.1.146.") == "connected to xxx.xxx.x.xxx.")
        #expect(Self.redacted("connected to 192.168.1.146. Done") == "connected to xxx.xxx.x.xxx. Done")
        #expect(Self.redacted("1.2.3.4.5") == "1.2.3.4.5")
    }

    @Test("Zero, the netmask and a four-part firmware version are masked (the last is a documented false positive)")
    func ipv4Masked() {
        #expect(Self.redacted("0.0.0.0") == "x.x.x.x")
        #expect(Self.redacted("255.255.255.0") == "xxx.xxx.xxx.x")
        #expect(Self.redacted("fw 2.1.0.12") == "fw x.x.x.xx")
    }

    @Test("Versions, times, channel labels, out-of-range groups and short numbers are left alone")
    func notMatched() {
        for text in ["1.07.2-40-g1b1b292b", "12:34:56", "ch:1", "LCL:3", "256.1.1.1", "4.06", "1.2.3", "1.2.3.1000"] {
            #expect(Self.redacted(text) == text, "\(text)")
            #expect(Self.kinds(text).isEmpty, "\(text)")
        }
    }

    // MARK: IPv6 and MAC in text

    @Test("IPv6 addresses are masked in their compressed, zoned, bracketed and IPv4-tailed forms")
    func ipv6Forms() {
        #expect(Self.redacted("2001:db8::8a2e:370:7334") == "xxxx:xxx::xxxx:xxx:xxxx")
        #expect(Self.redacted("fe80::1%en0") == "xxxx::x%en0")
        #expect(Self.redacted("[fe80::1]:80") == "[xxxx::x]:80")
        #expect(Self.redacted("::ffff:192.168.1.5") == "::xxxx:xxx.xxx.x.x")
        #expect(Self.redacted("2001:0db8:85a3:0000:0000:8a2e:0370:7334") == "xxxx:xxxx:xxxx:xxxx:xxxx:xxxx:xxxx:xxxx")
        #expect(Self.redacted("addr:fe80::1 up") == "addr:xxxx::x up")
        #expect(Self.kinds("fe80::1%en0") == [.ipv6Text])
    }

    @Test("An IPv6 address with its IPv4 tail is one redaction, masked once")
    func ipv6WithTail() {
        let result = Redactor.redact(Array("::ffff:192.168.1.5".utf8), context: .none)
        #expect(result.redactions == [Redaction(offset: 0, length: 18, kind: .ipv6Text)])
    }

    @Test("Six colons without a double colon, or a group of five hex digits, are not IPv6")
    func ipv6NotMatched() {
        for text in ["1:2:3:4:5:6:7", "::"] {
            #expect(Self.kinds(text).allSatisfy { $0 != .ipv6Text }, "\(text)")
        }
        // A five-digit group can't start an address, but its last four digits can: the retry that finds an address
        // after a label ending in a hex letter (deadfe80::1) masks 2345::1 too, leaning toward masking.
        #expect(Self.redacted("12345::1") == "1xxxx::x")
        // Likewise a `::` after a label's colon starts an address, so the b of a:::b is masked.
        #expect(Self.redacted("a:::b") == "a:::x")
    }

    @Test("A full or compressed IPv6 address after a label ending in a hex character is masked")
    func ipv6AfterHexLabel() {
        // The label's 6 could be the address's first group, so it is masked too.
        #expect(Self.redacted("ipv6:2001:db8:85a3:0:0:8a2e:370:7334") == "ipvx:xxxx:xxx:xxxx:x:x:xxxx:xxx:xxxx")
        #expect(Self.redacted("ipv6:2001:db8:85a3:1::8a2e:370:7334") == "ipvx:xxxx:xxx:xxxx:x::xxxx:xxx:xxxx")
        #expect(Self.redacted("deadfe80::1") == "deadxxxx::x")
        #expect(Self.redacted("ip:::ffff:10.0.0.1") == "ip:::xxxx:xx.x.x.x")
        // Nine groups: either eight could be the address, so every group that is part of an address is masked.
        #expect(Self.redacted("2001:db8:85a3:0:0:8a2e:370:7334:beef") == "xxxx:xxx:xxxx:x:x:xxxx:xxx:xxxx:xxxx")
        #expect(Self.redacted("mac:9:0:8333:60:969:66:9543:e9") == "mxx:x:x:xxxx:xx:xxx:xx:xxxx:xx")
        #expect(Self.redacted("abcd:1:2:3:4:5:6:7:8") == "xxxx:x:x:x:x:x:x:x:x")
        #expect(Self.kinds("ipv6:2001:db8:85a3:0:0:8a2e:370:7334") == [.ipv6Text])
    }

    @Test("MAC addresses are masked with colons or dashes")
    func macs() {
        #expect(Self.redacted("mac 00:1A:2b:3C:4d:5E!") == "mac xx:xx:xx:xx:xx:xx!")
        #expect(Self.redacted("00-1a-2b-3c-4d-5e") == "xx-xx-xx-xx-xx-xx")
        #expect(Self.kinds("00-1a-2b-3c-4d-5e") == [.macText])
        #expect(Self.redacted("00:1a:2b:3c:4d") == "00:1a:2b:3c:4d")
        #expect(Self.redacted("00:1a-2b:3c:4d:5e") == "00:1a-2b:3c:4d:5e")
    }

    @Test("A MAC address after a label is masked, and the label's letters stay")
    func macAfterLabel() {
        #expect(Self.redacted("MAC:00:11:22:33:44:55") == "MAC:xx:xx:xx:xx:xx:xx")
        #expect(Self.redacted("mac:aa:bb:cc:dd:ee:ff") == "mac:xx:xx:xx:xx:xx:xx")
        #expect(Self.redacted("ID AC00:11:22:33:44:55") == "ID ACxx:xx:xx:xx:xx:xx")
        #expect(Self.redacted("mac=00-1a-2b-3c-4d-5e") == "mac=xx-xx-xx-xx-xx-xx")
        #expect(Self.kinds("MAC:00:11:22:33:44:55") == [.macText])
        // A pair touching a letter is the address's first pair when only five follow.
        #expect(Self.redacted("xaa:bb:cc:dd:ee:ff") == "xxx:xx:xx:xx:xx:xx")
        for text in ["12:34:56", "LCL:3", "MAC:00:11:22:33"] {
            #expect(Self.redacted(text) == text, "\(text)")
        }
    }

    @Test("A run of more than six hex pairs is masked whole")
    func macLongRun() {
        #expect(Self.redacted("00:11:22:33:44:55:66") == "xx:xx:xx:xx:xx:xx:xx")
    }

    @Test("Redacting twice changes nothing more")
    func idempotent() {
        let once = Self.redacted("WING,192.168.1.71 fe80::1 00:1a:2b:3c:4d:5e")
        #expect(Self.redacted(once) == once)
    }

    // MARK: Replies

    @Test("A WING identity reply keeps its shape; its address, name and serial are masked")
    func wingReply() {
        let reply = "WING,192.168.1.71,PGM,ngc-full,S1234ABC5678,3.0.5"
        let masked = Self.redacted(reply)
        #expect(masked == "WING,xxx.xxx.x.xx,xxx,ngc-full,xxxxxxxxxxxx,3.0.5")
        #expect(masked.utf8.count == reply.utf8.count)
        #expect(Set(Self.kinds(reply)) == [.ipv4Text, .networkName, .serial])
    }

    @Test("A WING reply's serial is masked even when the reply ends without a firmware field or with a NUL")
    func wingReplyShort() {
        #expect(Self.redacted("WING,10.0.0.2,FOH,wing-rack,ABC123\0\0") == "WING,xx.x.x.x,xxx,wing-rack,xxxxxx\0\0")
    }

    @Test("A WING name with a comma is masked whole, and the serial is still found by counting from the right")
    func wingReplyCommaName() {
        let reply = "WING,192.168.1.71,Main, FOH,ngc-full,S12345,3.0"
        #expect(Self.redacted(reply) == "WING,xxx.xxx.x.xx,xxxxxxxxx,ngc-full,xxxxxx,3.0")
        #expect(Self.redacted("WING,10.0.0.2,A,B,C,wing-rack,S9\n") == "WING,xx.x.x.x,xxxxx,wing-rack,xx\n")
    }

    @Test("A WING serial is masked when the last field is empty, undotted or not a version, by masking the last two")
    func wingReplyOddFirmware() {
        #expect(Self.redacted("WING,192.168.1.71,Main,ngc-full,S12345,") == "WING,xxx.xxx.x.xx,xxxx,ngc-full,xxxxxx,")
        #expect(Self.redacted("WING,192.168.1.71,Main,ngc-full,S12345,V3.0") == "WING,xxx.xxx.x.xx,xxxx,ngc-full,xxxxxx,xxxx")
        #expect(Self.redacted("WING,192.168.1.71,Main,ngc-full,S12345,3") == "WING,xxx.xxx.x.xx,xxxx,ngc-full,xxxxxx,x")
        #expect(Self.redacted("WING,192.168.1.71,A,B,ngc-full,S12345,,\n") == "WING,xxx.xxx.x.xx,xxx,ngc-full,xxxxxx,,\n")
    }

    @Test("Stray or blank fields after a WING serial don't move it: every field after the model is masked")
    func wingReplyStrayFields() {
        #expect(Self.redacted("WING,192.168.1.71,Main,ngc-full,S12345,,V3") == "WING,xxx.xxx.x.xx,xxxx,ngc-full,xxxxxx,,xx")
        #expect(Self.redacted("WING,192.168.1.71,Main,ngc-full,S12345,,3") == "WING,xxx.xxx.x.xx,xxxx,ngc-full,xxxxxx,,x")
        #expect(Self.redacted("WING,192.168.1.71,Main,ngc-full,S12345,V3, ") == "WING,xxx.xxx.x.xx,xxxx,ngc-full,xxxxxx,xx, ")
        #expect(Self.redacted("WING,192.168.1.71,Main,ngc-full,S12345, , ") == "WING,xxx.xxx.x.xx,xxxx,ngc-full,xxxxxx, , ")
    }

    @Test("Without a field that looks like a model, everything after the WING address is masked; spaces don't hide one")
    func wingReplyNoModel() {
        #expect(Self.redacted("WING,192.168.1.71,My,Name,NGC-X,S12345") == "WING,xxx.xxx.x.xx,xxxxxxxxxxxxxxxxxxxx")
        #expect(Self.redacted("WING, 192.168.1.71, My, Name, ngc-full, S12345")
            == "WING, xxx.xxx.x.xx,xxxxxxxxx, ngc-full,xxxxxxx")
    }

    @Test("A WING model is one of the known codes in any case, so a name or a serial shaped like one isn't taken for it")
    func wingReplyKnownModels() {
        #expect(Self.redacted("WING,192.168.1.71,stage-left,WING-RACK,S12345,1.07")
            == "WING,xxx.xxx.x.xx,xxxxxxxxxx,WING-RACK,xxxxxx,1.07")
        #expect(Self.redacted("WING,192.168.1.71,Main,ngc-full,s-12345,1.07") == "WING,xxx.xxx.x.xx,xxxx,ngc-full,xxxxxxx,1.07")
        #expect(Self.redacted("WING,10.0.0.2,FOH,wing-bk,S9,1.07") == "WING,xx.x.x.x,xxx,wing-bk,xx,1.07")
        #expect(Self.redacted("WING,10.0.0.2,FOH,Wing-Compact,S9") == "WING,xx.x.x.x,xxx,Wing-Compact,xx")
    }

    @Test("A real WING reply keeps its model and firmware; a dotted field right after the model is the serial")
    func wingReplyFirmwareKept() {
        #expect(Self.redacted("WING,192.168.1.71,PGM,ngc-full,S12345ABC,1.07.2-40-gabcdef")
            == "WING,xxx.xxx.x.xx,xxx,ngc-full,xxxxxxxxx,1.07.2-40-gabcdef")
        #expect(Self.redacted("WING,10.0.0.2,FOH,ngc-full,1.2345") == "WING,xx.x.x.x,xxx,ngc-full,xxxxxx")
    }

    @Test("A WING reply with a lowercase prefix, or with a letter glued to its front, is masked too")
    func wingReplyLowercase() {
        #expect(Self.redacted("reWING,10.0.0.2,FOH,wing-rack,ABC123") == "reWING,xx.x.x.x,xxx,wing-rack,xxxxxx")
        #expect(Self.redacted("wing,10.0.0.2,FOH,wing-rack,ABC123,3.0.5") == "wing,xx.x.x.x,xxx,wing-rack,xxxxxx,3.0.5")
    }

    @Test("An OSC string reply keeps its length a multiple of 4 and still decodes after masking")
    func oscFraming() throws {
        let message = OSCMessage("/xinfo", ["192.168.1.146", "XR18-2B-3C-4D", "XR18", "1.22"])
        let bytes = message.encoded()
        #expect(bytes.count % 4 == 0)
        let context = RedactionContext(networkNames: ["XR18-2B-3C-4D"])
        let result = Redactor.redact(bytes, context: context)
        #expect(result.bytes.count == bytes.count)
        let decoded = try OSCMessage(decoding: result.bytes)
        #expect(decoded == OSCMessage("/xinfo", ["xxx.xxx.x.xxx", "xxxxxxxxxxxxx", "XR18", "1.22"]))
    }

    /// An OSC message holding one blob of `text`: "/mc/raw", ",b", the size word, then the text padded to 4 bytes.
    static func blobMessage(_ text: String) -> (header: [UInt8], bytes: [UInt8]) {
        let data = Array(text.utf8)
        let header = Array("/mc/raw\0,b\0\0".utf8) + withUnsafeBytes(of: UInt32(data.count).bigEndian, Array.init)
        return (header, header + data + [UInt8](repeating: 0, count: (4 - data.count % 4) % 4))
    }

    /// A blob's text padded with z to `size` bytes.
    static func padded(_ text: String, to size: Int) -> String { text + String(repeating: "z", count: size - text.utf8.count) }

    @Test("A blob whose size byte is a digit before an address-like text keeps its size, and the text is masked")
    func blobSizeBeforeAddress() {
        // Size 49 is "1" and size 53 is "5": joined to the text, they would make 192.168.1.5 and 51:2:3:4:5:6:7:8.
        for (text, size, expected) in [("92.168.1.5 is the mixer", 49, "xx.xxx.x.x is the mixer"),
                                       ("1:2:3:4:5:6:7:8 host", 53, "x:x:x:x:x:x:x:x host")] {
            let (header, bytes) = Self.blobMessage(Self.padded(text, to: size))
            #expect(header.last == UInt8(size))
            let masked = Redactor.redact(bytes, context: .none).bytes
            #expect(masked.count == bytes.count)
            #expect(Array(masked.prefix(header.count)) == header, "the size word changed for \(text)")
            let data = String(decoding: masked[header.count..<(header.count + size)], as: UTF8.self)
            #expect(data == Self.padded(expected, to: size))
        }
    }

    @Test("An int argument whose last byte is a digit before an address-like string keeps its value")
    func intBeforeAddress() throws {
        let bytes = OSCMessage("/mc/raw", [.int(49), .string("92.168.1.5")]).encoded()
        #expect(try OSCMessage(decoding: bytes) == OSCMessage("/mc/raw", [.int(49), .string("92.168.1.5")]))
        let masked = Redactor.redact(bytes, context: .none).bytes
        #expect(try OSCMessage(decoding: masked) == OSCMessage("/mc/raw", [.int(49), .string("xx.xxx.x.x")]))
    }

    @Test("Bytes that aren't OSC to their end are read as text: an address after a NUL is masked")
    func notOSCAfterNUL() {
        #expect(Self.redacted("A\010.1.2.3 is the mixer") == "A\0xx.x.x.x is the mixer")
        #expect(Self.redacted("status: o\010.0.0.7 answered") == "status: o\0xx.x.x.x answered")
        #expect(Self.redacted("ab\000:11:22:33:44:55 mac") == "ab\0xx:xx:xx:xx:xx:xx mac")
        #expect(Self.redacted("/status\0,mixer at 192.168.1.5 mac 00:11:22:33:44:55\0")
            == "/status\0,mixer at xxx.xxx.x.x mac xx:xx:xx:xx:xx:xx\0")
        #expect(Self.redacted("OK\0192.168.1.5") == "OK\0xxx.xxx.x.x")
        let midi: [UInt8] = [0xB0, 0x63, 0x00] + Array("10.0.0.5".utf8)
        #expect(Redactor.redact(midi, context: .none).bytes == [0xB0, 0x63, 0x00] + Array("xx.x.x.x".utf8))
    }

    @Test("An address in the OSC address itself is still masked")
    func addressInOSCAddress() throws {
        let masked = Redactor.redact(OSCMessage("/host/192.168.1.5", [.int(1)]).encoded(), context: .none).bytes
        #expect(try OSCMessage(decoding: masked) == OSCMessage("/host/xxx.xxx.x.x", [.int(1)]))
    }

    @Test("Long runs of hex digits and colons are redacted in well under a second")
    func longRunsAreFast() {
        for unit in ["a:", "ab:", "abcd:", "a", "1:", "::", "1.1.1.1:"] {
            let bytes = Array(String(repeating: unit, count: 32 * 1024 / unit.utf8.count).utf8)
            let clock = ContinuousClock()
            var count = 0
            let elapsed = clock.measure { count = Redactor.redact(bytes, context: .none).bytes.count }
            #expect(count == bytes.count)
            #expect(elapsed < .seconds(2), "\(unit) run took \(elapsed)")
        }
    }

    @Test("The network name is masked by value in a /status reply, in any case")
    func networkName() throws {
        let bytes = OSCMessage("/status", ["active", "192.168.1.62", "Studio Mixer"]).encoded()
        let result = Redactor.redact(bytes, context: RedactionContext(networkNames: ["studio mixer"]))
        #expect(try OSCMessage(decoding: result.bytes) == OSCMessage("/status", ["active", "xxx.xxx.x.xx", "xxxxxxxxxxxx"]))
        #expect(result.redactions.contains { $0.kind == .networkName && $0.length == 12 })
    }

    @Test("A network name that matches the OSC type tags leaves them alone, so the message still decodes")
    func networkNameInTypeTags() throws {
        let bytes = OSCMessage("/xinfo", ["192.168.1.146", "ss-mixer", "XR18", "1.22"]).encoded()
        let result = Redactor.redact(bytes, context: RedactionContext(networkNames: ["ss"]))
        #expect(result.bytes.count == bytes.count)
        #expect(try OSCMessage(decoding: result.bytes) == OSCMessage("/xinfo", ["xxx.xxx.x.xxx", "xx-mixer", "XR18", "1.22"]))
    }

    @Test("A network name that matches the OSC address leaves it alone, but its arguments are masked")
    func networkNameInAddress() throws {
        let bytes = OSCMessage("/status", ["active", "192.168.1.62", "ST"]).encoded()
        let result = Redactor.redact(bytes, context: RedactionContext(networkNames: ["ST"]))
        #expect(try OSCMessage(decoding: result.bytes) == OSCMessage("/status", ["active", "xxx.xxx.x.xx", "xx"]))
    }

    @Test("The path text inside an X32 node reply is an argument, so a network name in it is masked")
    func networkNameInNodeReply() {
        // node\0\0\0\0 ,s\0\0 then the string: the address "node" has no slash, so it's built by hand.
        let text = Array("/no/01 \"no\"".utf8)
        var bytes = Array("node".utf8) + [0, 0, 0, 0] + Array(",s".utf8) + [0, 0]
        bytes += text + [UInt8](repeating: 0, count: 4 - text.count % 4)
        let masked = Redactor.redact(bytes, context: RedactionContext(networkNames: ["no"])).bytes
        #expect(Array(masked[0..<12]) == Array(bytes[0..<12]))
        #expect(String(decoding: masked[12...], as: UTF8.self).hasPrefix("/xx/01 \"xx\""))
    }

    @Test("A network name that matches a bundled message's address or type tags leaves the bundle readable")
    func networkNameInBundle() throws {
        let message = OSCMessage("/status", ["active", "St"]).encoded()
        var bytes = Array("#bundle".utf8) + [0] + [0, 0, 0, 0, 0, 0, 0, 1]
        bytes += [0, 0, 0, UInt8(message.count)] + message
        let masked = Redactor.redact(bytes, context: RedactionContext(networkNames: ["st", "bundle"])).bytes
        #expect(Array(masked[0..<20]) == Array(bytes[0..<20]))
        #expect(try OSCMessage(decoding: Array(masked[20...])) == OSCMessage("/status", ["active", "xx"]))
    }

    @Test("An empty or one-byte network name masks nothing")
    func shortNetworkName() {
        #expect(Self.redacted("abc", RedactionContext(networkNames: ["", "a"])) == "abc")
    }

    @Test("A multi-byte network name is masked byte for byte, so the length stays")
    func unicodeName() {
        let text = "name: Bühne 1"
        let masked = Redactor.redact(Array(text.utf8), context: RedactionContext(networkNames: ["Bühne 1"])).bytes
        #expect(masked.count == text.utf8.count)
        #expect(String(decoding: masked, as: UTF8.self) == "name: " + String(repeating: "x", count: "Bühne 1".utf8.count))
    }

    // MARK: Binary

    @Test("A known address is masked with zero bytes in big- and little-endian order, and as IPv6")
    func binary() {
        let mixer: [UInt8] = [192, 168, 1, 146]
        let v6: [UInt8] = [0xfe, 0x80, 0, 0, 0, 0, 0, 0, 0x12, 0x34, 0x56, 0x78, 0x9a, 0xbc, 0xde, 0xf0]
        var buffer: [UInt8] = [7, 7]
        buffer += mixer
        buffer.append(9)
        buffer += Array(mixer.reversed())
        buffer.append(9)
        buffer += v6
        buffer.append(5)
        let context = RedactionContext(knownAddresses: [mixer, v6])
        let result = Redactor.redact(buffer, context: context)
        var expected: [UInt8] = [7, 7, 0, 0, 0, 0, 9, 0, 0, 0, 0, 9]
        expected += [UInt8](repeating: 0, count: 16)
        expected.append(5)
        #expect(result.bytes == expected)
        #expect(result.redactions == [
            Redaction(offset: 2, length: 4, kind: .knownAddressBinary),
            Redaction(offset: 7, length: 4, kind: .knownAddressBinary),
            Redaction(offset: 12, length: 16, kind: .knownAddressBinary),
        ])
    }

    @Test("The network's addresses come from the device, the mixer and the netmask: with the broadcast and the gateway")
    func networkAddresses() {
        let addresses = RedactionContext.networkAddresses(
            device: [192, 168, 1, 23], mixer: [192, 168, 1, 146], netmask: [255, 255, 255, 0])
        #expect(addresses == [
            [192, 168, 1, 23], [192, 168, 1, 146], [255, 255, 255, 0], [192, 168, 1, 255], [192, 168, 1, 1],
        ])
        // No netmask: a /24 is assumed for the broadcast and the gateway, and nothing is listed twice.
        #expect(RedactionContext.networkAddresses(device: [10, 0, 0, 1], mixer: nil, netmask: nil) == [
            [10, 0, 0, 1], [10, 0, 0, 255],
        ])
    }

    @Test("An all-zero or malformed known address masks nothing")
    func zeroAddress() {
        let buffer: [UInt8] = [0, 0, 0, 0, 1, 2, 3]
        let result = Redactor.redact(buffer, context: RedactionContext(knownAddresses: [[0, 0, 0, 0], [1, 2, 3]]))
        #expect(result.bytes == buffer)
        #expect(result.redactions.isEmpty)
    }

    // MARK: Soundcraft Ui lines

    @Test("A Soundcraft Ui line whose key is on the denylist has its value masked at the same length")
    func uiLines() {
        let text = "3:::SETD^i.0.mix^0.5\n3:::SETS^settings.wifi.ssid^HomeNet\nSETS^settings.ip^10.1.1.4\nSETD^i.0.keysrc^1"
        #expect(Self.redacted(text) ==
            "3:::SETD^i.0.mix^0.5\n3:::SETS^settings.wifi.ssid^xxxxxxx\nSETS^settings.ip^xxxxxxxx\nSETD^i.0.keysrc^1")
        #expect(Self.kinds(text).contains(.deniedValue))
    }

    // MARK: Capture

    @Test("Capturing bytes redacts them, then keeps them as base64 with their length")
    func capture() throws {
        let raw = Redactor.capture(Array("ip 10.0.0.2".utf8), context: .none)
        #expect(raw.length == 11 && raw.originalLength == 11)
        #expect(!raw.droppedForPrivacy)
        #expect(raw.isTruncated == false)
        #expect(raw.bytes == Array("ip xx.x.x.x".utf8))
        #expect(raw.redactions == [Redaction(offset: 3, length: 8, kind: .ipv4Text)])
        let json = String(decoding: try JSONEncoder().encode(raw), as: UTF8.self)
        #expect(!json.contains("10.0.0.2"))
        #expect(try JSONDecoder().decode(RawBytes.self, from: JSONEncoder().encode(raw)) == raw)
    }

    @Test("A capture over the limit is masked first, then cut, so an address across the cut never shows")
    func truncation() {
        let raw = Redactor.capture(Array("abc 192.168.1.146 def".utf8), context: .none, limit: 10)
        #expect(raw.length == 10 && raw.originalLength == 21 && raw.isTruncated)
        #expect(raw.bytes == Array("abc xxx.xx".utf8))
        #expect(raw.redactions == [Redaction(offset: 4, length: 6, kind: .ipv4Text)])
    }

    @Test("An OSC reply at a denied address is dropped whole: no bytes, but its lengths and the flag")
    func capturedDeniedOSC() {
        let bytes = OSCMessage("/-prefs/ip/addr/0", [.int(192)]).encoded()
        let raw = Redactor.capture(bytes, context: .none)
        #expect(raw.droppedForPrivacy)
        #expect(raw.base64.isEmpty && raw.length == 0 && raw.originalLength == bytes.count)
        #expect(raw.redactions.isEmpty)
    }

    /// An OSC message built by hand, for addresses the OSC module won't encode.
    static func oscBytes(address: [UInt8], string: String) -> [UInt8] {
        func padded(_ bytes: [UInt8]) -> [UInt8] { bytes + [UInt8](repeating: 0, count: 4 - bytes.count % 4) }
        return padded(address) + padded(Array(",s".utf8)) + padded(Array(string.utf8))
    }

    @Test("An OSC message whose address isn't ASCII is still checked against the denylist, and dropped")
    func capturedDeniedNonASCIIAddress() {
        let bytes = Self.oscBytes(address: Array("/-prefs/é/ip".utf8), string: "Home WiFi")
        let raw = Redactor.capture(bytes, context: .none)
        #expect(raw.droppedForPrivacy)
        #expect(raw.base64.isEmpty)
    }

    @Test("An OSC message whose address is longer than 256 bytes is still checked against the denylist, and dropped")
    func capturedDeniedLongAddress() {
        let address = "/" + String(repeating: "a", count: 294) + "/ssid"
        #expect(address.utf8.count == 300)
        let raw = Redactor.capture(Self.oscBytes(address: Array(address.utf8), string: "Home WiFi"), context: .none)
        #expect(raw.droppedForPrivacy)
        #expect(raw.base64.isEmpty)
    }

    @Test("An OSC message whose address has no leading slash is still checked against the denylist, and dropped")
    func capturedDeniedNoSlashAddress() {
        let short = Self.oscBytes(address: Array("-prefs/é/ip".utf8), string: "Home WiFi")
        #expect(Redactor.capture(short, context: .none).droppedForPrivacy)
        let long = Self.oscBytes(address: Array(("-prefs/" + String(repeating: "a", count: 300)).utf8), string: "Home WiFi")
        #expect(Redactor.capture(long, context: .none).droppedForPrivacy)
        // A long text line that isn't OSC (no type tags after its NUL) is kept.
        let line = Array(("note: " + String(repeating: "a", count: 300) + "/ip").utf8) + [0, 0, 0, 0] + Array("tail".utf8)
        #expect(!Redactor.capture(line, context: .none).droppedForPrivacy)
    }

    @Test("Bytes that start like an OSC address but have no end to it are dropped, since they can't be checked")
    func capturedUnreadableAddress() {
        let raw = Redactor.capture(Array("/-prefs/ssid Home WiFi".utf8), context: .none)
        #expect(raw.droppedForPrivacy)
        // A long allowed address is kept.
        let address = "/" + String(repeating: "a", count: 299)
        #expect(!Redactor.capture(Self.oscBytes(address: Array(address.utf8), string: "ok"), context: .none).droppedForPrivacy)
    }

    // MARK: Coding

    @Test("A redaction kind from a later release decodes, and encodes back as it was")
    func unknownKind() throws {
        let json = Data(#"{"offset":0,"length":1,"kind":"futureKind"}"#.utf8)
        let redaction = try JSONDecoder().decode(Redaction.self, from: json)
        #expect(redaction.kind.rawValue == "futureKind")
        #expect(redaction.offset == 0 && redaction.length == 1)
        let again = try JSONDecoder().decode(Redaction.self, from: JSONEncoder().encode(redaction))
        #expect(again == redaction)
        #expect(String(decoding: try JSONEncoder().encode(Redaction(offset: 1, length: 2, kind: .ipv4Text)), as: UTF8.self)
            .contains(#""kind":"ipv4Text""#))
    }

    @Test("A denied entry keeps its address string, with droppedForPrivacy set and an empty base64")
    func deniedEntry() throws {
        let entry = Redactor.entry(address: "/-prefs/name", bytes: Array("secret".utf8), context: .none)
        #expect(entry.address == "/-prefs/name")
        #expect(entry.bytes.droppedForPrivacy && entry.bytes.base64.isEmpty)
        let json = String(decoding: try JSONEncoder().encode(entry), as: UTF8.self)
        #expect(json.contains("-prefs") && !json.contains("c2VjcmV0"))
    }

    @Test("An allowed entry is redacted, and an address in its address string is masked too")
    func allowedEntry() {
        let entry = Redactor.entry(address: "/ch/01/config/name", bytes: Array("Kick 10.0.0.9".utf8), context: .none)
        #expect(!entry.bytes.droppedForPrivacy)
        #expect(entry.bytes.bytes == Array("Kick xx.x.x.x".utf8))
        #expect(Redactor.entry(address: "/node 10.0.0.9", bytes: [], context: .none).address == "/node xx.x.x.x")
    }

    @Test("A timed capture keeps its time with the redacted bytes")
    func timed() throws {
        let timed = TimedRaw(atMilliseconds: 1_250, bytes: Redactor.capture(Array("ok".utf8), context: .none))
        #expect(try JSONDecoder().decode(TimedRaw.self, from: JSONEncoder().encode(timed)) == timed)
    }
}
