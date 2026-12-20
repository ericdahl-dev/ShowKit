import Foundation
import OSC
import Testing

@testable import MixerDiagnostics

/// A seeded random search for leaks (#71): thousands of inputs, each hiding one sensitive value among random labels and
/// text, as plain text, in an OSC string and in an OSC blob. The seed is fixed, so a failure reproduces. Forms the
/// redactor deliberately leaves alone are never made: five-part dotted numbers, an IPv6 `%zone`, a network name under
/// 2 bytes, and a digit touching an IPv4 address.
@Suite("Redactor leak search")
struct RedactorLeakTests {
    /// SplitMix64: small, fast and the same on every platform.
    struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9e37_79b9_7f4a_7c15
            var z = state
            z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
            z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
            return z ^ (z >> 31)
        }
    }

    /// One input: the text around the value, the sensitive strings that must not survive, and the context.
    struct Case {
        var text: String
        var secrets: [String]
        var context: RedactionContext = .none
    }

    enum Kind: CaseIterable { case ipv4, ipv6, mac, wing, networkName }

    // No x: masks are made of it, so a name or text of x would look like a leak.
    static let filler = Array("ghijklmnopqrstuvwyzGHIJKLMNOPQRSTUVWYZ ,;!?_()")

    static func text(_ count: Int, _ rng: inout SeededGenerator) -> String {
        String((0..<count).map { _ in filler.randomElement(using: &rng)! })
    }

    static func hexGroup(_ rng: inout SeededGenerator, upper: Bool, length: Int? = nil) -> String {
        let count = length ?? Int.random(in: 1...4, using: &rng)
        let digits = (0..<count).map { _ in String(Int.random(in: 0..<16, using: &rng), radix: 16) }.joined()
        return upper ? digits.uppercased() : digits
    }

    static func ipv4(_ rng: inout SeededGenerator) -> String {
        (0..<4).map { _ in String(Int.random(in: 0...255, using: &rng)) }.joined(separator: ".")
    }

    /// A label before the value: ending in a letter, a hex character (a digit only where the value allows it), `:`, `=`
    /// or a space.
    static func label(_ rng: inout SeededGenerator, digitAllowed: Bool) -> String {
        var labels = ["MAC:", "mac:", "ipv6:", "ip:", "id ", "x=", "addr ", "dead", "ID AC", "f", "Ab", "x", "serial=", "net:",
                      "ab:", "IP", "", "beef=", "c:"]
        if digitAllowed { labels += ["v6", "id0", "ab1"] }
        return labels.randomElement(using: &rng)!
    }

    /// The text after the value: never a digit, a hex letter, a dot, a colon or a `%`, which would change the value.
    static func suffix(_ rng: inout SeededGenerator) -> String {
        text(Int.random(in: 0...8, using: &rng), &rng)
    }

    static func makeCase(_ kind: Kind, _ rng: inout SeededGenerator) -> Case {
        let prefix = text(Int.random(in: 0...8, using: &rng), &rng)
        let upper = Bool.random(using: &rng)
        switch kind {
        case .ipv4:
            let address = ipv4(&rng)
            let tail = ["", ".", ":\(Int.random(in: 1...65535, using: &rng))"].randomElement(using: &rng)!
            return Case(text: prefix + label(&rng, digitAllowed: false) + address + tail + suffix(&rng), secrets: [address])
        case .ipv6:
            let address: String
            switch Int.random(in: 0..<4, using: &rng) {
            case 0: address = (0..<8).map { _ in hexGroup(&rng, upper: upper) }.joined(separator: ":")
            case 1:
                let left = Int.random(in: 0...3, using: &rng)
                let right = Int.random(in: 1...(6 - left), using: &rng)
                address = (0..<left).map { _ in hexGroup(&rng, upper: upper) }.joined(separator: ":") + "::"
                    + (0..<right).map { _ in hexGroup(&rng, upper: upper) }.joined(separator: ":")
            case 2: address = "::" + (upper ? "FFFF" : "ffff") + ":" + ipv4(&rng)
            default: address = (upper ? "FE80" : "fe80") + "::" + hexGroup(&rng, upper: upper)
            }
            return Case(text: prefix + label(&rng, digitAllowed: true) + address + suffix(&rng), secrets: [address])
        case .mac:
            let separator = Bool.random(using: &rng) ? ":" : "-"
            let address = (0..<6).map { _ in hexGroup(&rng, upper: upper, length: 2) }.joined(separator: separator)
            return Case(text: prefix + label(&rng, digitAllowed: true) + address + suffix(&rng), secrets: [address])
        case .wing:
            let words = (0..<Int.random(in: 1...3, using: &rng)).map { _ in "Q" + text(Int.random(in: 2...5, using: &rng), &rng) }
            let name = words.joined(separator: [",", ", ", " "].randomElement(using: &rng)!)
            let serial = "S" + (0..<Int.random(in: 5...10, using: &rng)).map { _ in
                String(Int.random(in: 0..<36, using: &rng), radix: 36).uppercased()
            }.joined()
            let model = ["ngc-full", "wing-rack", "wing-compact"].randomElement(using: &rng)!
            let firmware = Bool.random(using: &rng) ? ",3.\(Int.random(in: 0...9, using: &rng)).\(Int.random(in: 0...9, using: &rng))" : ""
            let wing = upper ? "WING," : "wing,"
            let reply = wing + ipv4(&rng) + "," + name + "," + model + "," + serial + firmware
            let before = ["", "\n", " ", "= ", "reply: "].randomElement(using: &rng)!
            return Case(text: prefix + before + reply + "\n" + suffix(&rng), secrets: [name, serial])
        case .networkName:
            let name = text(Int.random(in: 2...12, using: &rng), &rng)
                .replacingOccurrences(of: " ", with: Bool.random(using: &rng) ? " " : "-")
            guard name.trimmingCharacters(in: .whitespaces).utf8.count >= 2 else { return makeCase(.networkName, &rng) }
            let shown = upper ? name.uppercased() : name.lowercased()
            return Case(text: prefix + label(&rng, digitAllowed: true) + shown + suffix(&rng), secrets: [name],
                        context: RedactionContext(networkNames: [name]))
        }
    }

    static func leaks(_ output: [UInt8], _ secrets: [String]) -> [String] {
        let lowered = String(decoding: output, as: UTF8.self).lowercased()
        return secrets.filter { lowered.contains($0.lowercased()) }
    }

    static func padded(_ bytes: [UInt8]) -> [UInt8] { bytes + [UInt8](repeating: 0, count: 4 - bytes.count % 4) }

    @Test("No hidden address, MAC, WING name or serial, or network name survives, in text, an OSC string or a blob")
    func seededSearch() throws {
        var rng = SeededGenerator(state: 0x5348_4f57_4b49_5437)
        var failures: [String] = []
        for index in 0..<3_000 {
            let kind = Kind.allCases[index % Kind.allCases.count]
            let input = Self.makeCase(kind, &rng)
            let text = Array(input.text.utf8)

            // Plain text.
            let plain = Redactor.capture(text, context: input.context)
            if !plain.droppedForPrivacy {
                if plain.length != text.count { failures.append("length \(input.text)") }
                for secret in Self.leaks(plain.bytes, input.secrets) { failures.append("text: \(secret) in \(input.text)") }
            }

            // An OSC string argument: it still decodes, and the string holds no secret.
            let message = OSCMessage("/mc/raw", [.string(input.text)]).encoded()
            let osc = Redactor.capture(message, context: input.context)
            if !osc.droppedForPrivacy {
                if osc.length != message.count { failures.append("osc length \(input.text)") }
                if let decoded = try? OSCMessage(decoding: osc.bytes), decoded.address == "/mc/raw", decoded.arguments.count == 1,
                   case .string(let string) = decoded.arguments[0] {
                    for secret in Self.leaks(Array(string.utf8), input.secrets) { failures.append("osc: \(secret) in \(input.text)") }
                } else {
                    failures.append("osc doesn't decode: \(input.text)")
                }
            }

            // An OSC blob: its framing (address, type tags and size) stays, and the data holds no secret.
            let header = Self.padded(Array("/mc/raw".utf8)) + Self.padded(Array(",b".utf8))
                + withUnsafeBytes(of: UInt32(text.count).bigEndian, Array.init)
            let blob = header + text + [UInt8](repeating: 0, count: (4 - text.count % 4) % 4)
            let blobRaw = Redactor.capture(blob, context: input.context)
            if !blobRaw.droppedForPrivacy {
                let output = blobRaw.bytes
                if output.count != blob.count || Array(output.prefix(header.count)) != header {
                    failures.append("blob framing \(input.text)")
                } else {
                    let data = Array(output[header.count..<(header.count + text.count)])
                    for secret in Self.leaks(data, input.secrets) { failures.append("blob: \(secret) in \(input.text)") }
                }
            }
        }
        #expect(failures.isEmpty, "\(failures.count) failures, first: \(failures.prefix(10))")
    }
}
