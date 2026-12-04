#if canImport(Network)
import Network
import Foundation
@testable import MixerLink
import Testing

@Suite("Mixer Link problems")
struct MixerLinkProblemTests {
    @Test("A Mixer that never answers is reported as no reply")
    func silentMixerIsNoReply() async throws {
        var state = FakeXAirMixer.State()
        state.answers = false
        let mixer = try await FakeXAirMixer(state)
        let driver = XAirDriver(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port), timeout: .milliseconds(200))

        await #expect(throws: MixerLinkProblem.noReply(host: "127.0.0.1")) {
            try await driver.identify()
        }
    }

    @Test("An address with nothing listening is reported as no reply")
    func nothingListeningIsNoReply() async throws {
        // Grab a free loopback port, then close it so nothing listens there.
        let port = try await FakeXAirMixer().port
        let driver = XAirDriver(endpoint: MixerEndpoint(host: "127.0.0.1", port: port), timeout: .milliseconds(300))

        await #expect(throws: MixerLinkProblem.noReply(host: "127.0.0.1")) {
            try await driver.identify()
        }
    }

    @Test("Network errors map to problems an operator can act on", arguments: [
        (NWError.posix(.ENETUNREACH), MixerLinkProblem.networkUnreachable),
        (NWError.posix(.EHOSTUNREACH), MixerLinkProblem.networkUnreachable),
        (NWError.posix(.ECONNREFUSED), MixerLinkProblem.noReply(host: "10.0.0.9")),
        (NWError.dns(-65570), MixerLinkProblem.localNetworkDenied),
        (NWError.posix(.ETIMEDOUT), MixerLinkProblem.noReply(host: "10.0.0.9")),
        (NWError.posix(.ECONNRESET), MixerLinkProblem.noReply(host: "10.0.0.9")),
        (NWError.posix(.EADDRNOTAVAIL), MixerLinkProblem.networkUnreachable),  // Wi-Fi changed or dropped
        (NWError.dns(-65554), MixerLinkProblem.hostNotFound("10.0.0.9")),  // no such record
        (NWError.dns(-65538), MixerLinkProblem.hostNotFound("10.0.0.9")),  // no such name
        (NWError.dns(-65568), MixerLinkProblem.hostNotFound("10.0.0.9")),  // timed out
        (NWError.posix(.EINVAL), MixerLinkProblem.cantConnect(host: "10.0.0.9", port: 10024, code: 22)),
    ])
    func networkErrorsMap(error: NWError, expected: MixerLinkProblem) {
        #expect(MixerLinkProblem(error, path: nil, host: "10.0.0.9", port: 10024) == expected)
    }

    @Test("A Network error with no words of its own keeps where it couldn't connect and its code, for the app's words")
    func unmappedKeepsWhereAndCode() {
        #expect(MixerLinkProblem(.posix(.EINVAL), path: nil, host: "192.168.1.146", port: 10024)
            == .cantConnect(host: "192.168.1.146", port: 10024, code: 22))
    }

    /// How an app words a problem (#41): one exhaustive switch, from what each case carries. If a case is added or
    /// loses a value, this stops compiling or its test fails, as each app's own mapping would.
    static func appWords(_ problem: MixerLinkProblem) -> String {
        switch problem {
        case .noReply(let host): "no reply at \(host)"
        case .networkUnreachable: "network unreachable"
        case .localNetworkDenied: "local network denied"
        case .invalidAddress(let text): "invalid address \(text)"
        case .hostNotFound(let host): "host not found \(host)"
        case .noPreamp(let channel): "no preamp on \(channel)"
        case .fedFromUSB(let channel): "fed from USB on \(channel)"
        case .gainMoveInterrupted(let step): "interrupted on \(step.channel)"
        case .gainMovedSinceStep: "moved since"
        case .cantConnect(let host, let port, let code): "can't connect to \(host):\(port) (\(code))"
        case .other(let description): "other: \(description)"
        }
    }

    @Test("Each problem carries the host, port, channel or step its words need", arguments: [
        (MixerLinkProblem.noReply(host: "10.0.0.9"), "no reply at 10.0.0.9"),
        (.networkUnreachable, "network unreachable"),
        (.localNetworkDenied, "local network denied"),
        (.invalidAddress("xr18..local"), "invalid address xr18..local"),
        (.hostNotFound("xr18.local"), "host not found xr18.local"),
        (.noPreamp(channel: 17), "no preamp on 17"),
        (.fedFromUSB(channel: 3), "fed from USB on 3"),
        (.gainMoveInterrupted(GainStep(channel: 5, headamp: 4, fromGainDb: 0, toGainDb: 6, held: [:], limitedBy: nil, restore: [:])),
         "interrupted on 5"),
        (.gainMovedSinceStep, "moved since"),
        (.cantConnect(host: "10.0.0.9", port: 10024, code: 22), "can't connect to 10.0.0.9:10024 (22)"),
        (.other("x"), "other: x"),
    ])
    func eachCaseCarriesWhatItNeeds(problem: MixerLinkProblem, words: String) {
        #expect(Self.appWords(problem) == words)
    }

    @Test("No text in MixerLink names an app: each app words its own problems (#41)")
    func noTextNamesAnApp() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/MixerLink").standardized
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty)
        let appNames = ["ShowRecorder", "SoundcheckPlayer", "Virtual Soundcheck"]
        for file in files {
            for (number, line) in try String(contentsOf: file, encoding: .utf8).split(separator: "\n").enumerated() {
                let code = line.trimmingCharacters(in: .whitespaces)
                guard !code.hasPrefix("//") else { continue }
                // Only what is between quotes: a comment after the code may name an app.
                let quoted = code.split(separator: "\"", omittingEmptySubsequences: false).enumerated()
                    .filter { $0.offset % 2 == 1 }.map(\.element)
                for name in appNames where quoted.contains(where: { $0.contains(name) }) {
                    Issue.record("\(file.lastPathComponent):\(number + 1) names \(name): \(code)")
                }
            }
        }
    }
}
#endif
