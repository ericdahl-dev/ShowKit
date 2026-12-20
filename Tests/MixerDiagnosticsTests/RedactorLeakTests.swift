import Foundation
import OSC
import Testing

@testable import MixerDiagnostics

/// A seeded random search for leaks (#71): thousands of inputs, each hiding one sensitive value among random labels and
/// text, as plain text, in an OSC string and in an OSC blob. Every hex digit of an address, and every byte of a name or
/// a serial, must be masked where it was put. The seed is fixed, so a failure reproduces. Forms the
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

    /// A sensitive value inside the input: where it is, and whether every byte must be masked (a name or a serial) or
    /// every hex digit (an address).
    struct Secret {
        var value: String
        var offset: Int
        var everyByte: Bool
    }

    /// One input: the text around the value, the sensitive values, and the context.
    struct Case {
        var text: String
        var secrets: [Secret]
        var context: RedactionContext = .none
    }

    /// A secret at the end of `before`, the text that comes ahead of it.
    static func secret(_ value: String, after before: String, everyByte: Bool = false) -> Secret {
        Secret(value: value, offset: before.utf8.count, everyByte: everyByte)
    }

    enum Kind: CaseIterable { case ipv4, ipv6, mac, wing, networkName, afterNUL }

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
            let before = prefix + label(&rng, digitAllowed: false)
            return Case(text: before + address + tail + suffix(&rng), secrets: [secret(address, after: before)])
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
            let before = prefix + label(&rng, digitAllowed: true)
            return Case(text: before + address + suffix(&rng), secrets: [secret(address, after: before)])
        case .mac:
            let separator = Bool.random(using: &rng) ? ":" : "-"
            let address = (0..<6).map { _ in hexGroup(&rng, upper: upper, length: 2) }.joined(separator: separator)
            let before = prefix + label(&rng, digitAllowed: true)
            return Case(text: before + address + suffix(&rng), secrets: [secret(address, after: before)])
        case .wing:
            let words = (0..<Int.random(in: 1...3, using: &rng)).map { _ in "Q" + text(Int.random(in: 2...5, using: &rng), &rng) }
            // Sometimes a name or a serial shaped like a model: only the known model codes anchor the reply.
            let name = Int.random(in: 0..<4, using: &rng) == 0 ? "stage-left"
                : words.joined(separator: [",", ", ", " "].randomElement(using: &rng)!)
            let serial = (Int.random(in: 0..<4, using: &rng) == 0 ? "s-" : "S") + (0..<Int.random(in: 5...10, using: &rng)).map { _ in
                String(Int.random(in: 0..<36, using: &rng), radix: 36).uppercased()
            }.joined()
            // The known models in any case, and one that isn't known, so every field after the address is masked.
            let model = ["ngc-full", "wing-rack", "wing-compact", "wing-bk", "WING-RACK", "Wing-Compact", "ngc-x"]
                .randomElement(using: &rng)!
            let digit = { (rng: inout SeededGenerator) in String(Int.random(in: 0...9, using: &rng)) }
            // A dotted version, none, an empty field, a V in front, no dot, or a version then an empty field; stray
            // empty or blank fields before or after the firmware.
            let firmware = [",3.\(digit(&rng)).\(digit(&rng))", "", ",", ",V3.\(digit(&rng))", ",\(digit(&rng))",
                            ",3.\(digit(&rng)),", ",,V3", ",,3", ",V3, ", ", , "].randomElement(using: &rng)!
            let wing = upper ? "WING," : "wing,"
            // Fields joined by a comma, or by a comma and a space.
            let separator = Bool.random(using: &rng) ? "," : ", "
            let before = prefix + ["", "\n", " ", "= ", "reply: "].randomElement(using: &rng)! + wing + ipv4(&rng) + separator
            let beforeSerial = before + name + separator + model + separator
            return Case(text: beforeSerial + serial + firmware + "\n" + suffix(&rng), secrets: [
                secret(name, after: before, everyByte: true), secret(serial, after: beforeSerial, everyByte: true),
            ])
        case .afterNUL:
            // A few bytes, a NUL, then an address in plain text: not OSC, so the address must be read as text.
            let address = Bool.random(using: &rng) ? ipv4(&rng)
                : (0..<6).map { _ in hexGroup(&rng, upper: upper, length: 2) }.joined(separator: ":")
            let before = text(Int.random(in: 1...10, using: &rng), &rng) + "\0"
            return Case(text: before + address + " " + suffix(&rng), secrets: [secret(address, after: before)])
        case .networkName:
            let name = text(Int.random(in: 2...12, using: &rng), &rng)
                .replacingOccurrences(of: " ", with: Bool.random(using: &rng) ? " " : "-")
            guard name.trimmingCharacters(in: .whitespaces).utf8.count >= 2 else { return makeCase(.networkName, &rng) }
            let shown = upper ? name.uppercased() : name.lowercased()
            let before = prefix + label(&rng, digitAllowed: true)
            return Case(text: before + shown + suffix(&rng), secrets: [secret(shown, after: before, everyByte: true)],
                        context: RedactionContext(networkNames: [name]))
        }
    }

    /// The secrets not fully masked in `output`, where the input text starts at `base`: a name or a serial must be all
    /// `x`, and every hex digit of an address must be `x`. A secret that survives whole anywhere after `base` is a leak as well.
    static func leaks(_ output: [UInt8], base: Int, _ input: Case) -> [String] {
        let lowered = String(decoding: output[min(base, output.count)...], as: UTF8.self).lowercased()
        return input.secrets.filter { secret in
            if lowered.contains(secret.value.lowercased()) { return true }
            return Array(secret.value.utf8).enumerated().contains { index, byte in
                let position = base + secret.offset + index
                guard position < output.count else { return true }
                return (secret.everyByte || Redactor.isHex(byte)) && output[position] != UInt8(ascii: "x")
            }
        }.map(\.value)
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
                for secret in Self.leaks(plain.bytes, base: 0, input) { failures.append("text: \(secret) in \(input.text)") }
            }

            // An OSC string argument: it still decodes, and the string holds no secret. A NUL can't be in one.
            if !text.contains(0) {
                let message = OSCMessage("/mc/raw", [.string(input.text)]).encoded()
                let osc = Redactor.capture(message, context: input.context)
                if !osc.droppedForPrivacy {
                    if osc.length != message.count { failures.append("osc length \(input.text)") }
                    if let decoded = try? OSCMessage(decoding: osc.bytes), decoded.address == "/mc/raw", decoded.arguments.count == 1,
                       case .string = decoded.arguments[0] {
                        // The string starts after "/mc/raw\0" and ",s\0\0".
                        for secret in Self.leaks(osc.bytes, base: 12, input) { failures.append("osc: \(secret) in \(input.text)") }
                    } else {
                        failures.append("osc doesn't decode: \(input.text)")
                    }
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
                    for secret in Self.leaks(output, base: header.count, input) { failures.append("blob: \(secret) in \(input.text)") }
                }
            }
        }
        #expect(failures.isEmpty, "\(failures.count) failures, first: \(failures.prefix(10))")
    }
}
