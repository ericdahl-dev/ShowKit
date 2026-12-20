import Foundation
import Testing

@testable import MixerDiagnostics

/// Round 2's IPv6 search (7d76934), copied as it was: brute force, quadratic on long runs, but the reference the faster
/// search must agree with (#71).
enum ReferenceIPv6 {
    private static let colon = UInt8(ascii: ":")
    private static let dot = UInt8(ascii: ".")
    private static func isHex(_ byte: UInt8) -> Bool { Redactor.isHex(byte) }
    private static func isDigit(_ byte: UInt8) -> Bool { Redactor.isDigit(byte) }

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
    static func ipv6Ranges(_ bytes: [UInt8], start: Int, end: Int) -> [Range<Int>] {
        if isIPv6(Array(bytes[start..<end])) { return [start..<end] }
        guard end - start > 2 else { return [] }
        var ends = [end]
        for index in stride(from: end - 1, to: start, by: -1) where bytes[index] == colon && isHex(bytes[index - 1]) {
            ends.append(index)
        }
        var ranges: [Range<Int>] = []
        for candidate in start..<end where isStart(bytes, candidate, run: start..<end) {
            // The longest address from this start; a shorter one from it lies inside.
            for candidateEnd in ends where candidateEnd > candidate && candidateEnd - candidate <= 45 {
                if isIPv6(Array(bytes[candidate..<candidateEnd])) {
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
    static func isStart(_ bytes: [UInt8], _ index: Int, run: Range<Int>) -> Bool {
        if index == run.lowerBound { return true }
        if bytes[index] == colon {
            return index + 1 < run.upperBound && bytes[index + 1] == colon && bytes[index - 1] == colon
        }
        guard isHex(bytes[index]) else { return false }
        if bytes[index - 1] == colon { return true }
        var groupEnd = index
        while groupEnd < run.upperBound, isHex(bytes[groupEnd]) { groupEnd += 1 }
        return groupEnd - index <= 4 && groupEnd < run.upperBound && bytes[groupEnd] == colon
    }

    static func isIPv6(_ run: [UInt8]) -> Bool {
        guard run.contains(where: isHex), run.filter({ $0 == colon }).count >= 2 else { return false }
        let text = String(decoding: run, as: UTF8.self)
        let halves = text.components(separatedBy: "::")
        guard halves.count <= 2 else { return false }
        var groups = 0
        for (halfIndex, half) in halves.enumerated() where !half.isEmpty {
            let parts = half.split(separator: ":", omittingEmptySubsequences: false)
            for (partIndex, part) in parts.enumerated() {
                let isLast = halfIndex == halves.count - 1 && partIndex == parts.count - 1
                if part.contains(".") {
                    guard isLast, ipv4End(Array(part.utf8), from: 0) == part.utf8.count else { return false }
                    groups += 2
                } else {
                    guard (1...4).contains(part.utf8.count), part.utf8.allSatisfy(isHex) else { return false }
                    groups += 1
                }
            }
        }
        return halves.count == 2 ? groups <= 7 : groups == 8
    }

    static func ipv4End(_ bytes: [UInt8], from start: Int) -> Int? {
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
}

@Suite("Redactor IPv6 search")
struct RedactorIPv6SearchTests {
    @Test("An address at the end of a long run of hex digits and colons is masked, as round 2's search masked it")
    func addressAtEndOfLongRun() {
        let inputs = [
            "ipv6:1111:2222:3333:4444:5555:6666:255.255.255.255",
            "mac=00:11:22:33:44:55:2001:db8:85a3::8a2e:370:7334",
            String(repeating: "deadbeef", count: 6) + ":fe80::1",
            "id=0123456789abcdef0123456789abcdef01234567:2001:db8::5",
            String(repeating: "a", count: 42) + ":2001:db8::1",
            String(repeating: "aaaa:", count: 12) + "2001:db8::1",
            String(repeating: "ffff:", count: 9) + "2001:db8::1",
        ]
        for input in inputs {
            let bytes = Array(input.utf8)
            #expect(Redactor.ipv6Matches(bytes) == ReferenceIPv6.ipv6Matches(bytes), "\(input)")
            // The address at the end: every hex digit of its last 7 bytes is masked.
            let masked = Redactor.redact(bytes, context: .none).bytes
            #expect(masked.suffix(7).allSatisfy { !Redactor.isHex($0) }, "\(input) -> \(String(decoding: masked, as: UTF8.self))")
        }
    }

    /// SplitMix64, so the run is the same every time.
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

    @Test("The IPv6 search finds what round 2's brute-force search found, on 3,000 random runs")
    func matchesReference() {
        var rng = SeededGenerator(state: 0x4950_7636)
        // Mostly hex digits and colons, with dots, letters that aren't hex, and spaces, so runs are long and varied.
        let alphabet = Array("0123456789abcdefABCDEF:::::..g z")
        var differences: [String] = []
        for _ in 0..<3_000 {
            let count = Int.random(in: 1...160, using: &rng)
            let text = String((0..<count).map { _ in alphabet.randomElement(using: &rng)! })
            let bytes = Array(text.utf8)
            if Redactor.ipv6Matches(bytes) != ReferenceIPv6.ipv6Matches(bytes) { differences.append(text) }
        }
        #expect(differences.isEmpty, "\(differences.count) differ, first: \(differences.prefix(5))")
    }
}
