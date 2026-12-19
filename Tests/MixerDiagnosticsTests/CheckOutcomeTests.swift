import Foundation
import Testing

@testable import MixerDiagnostics

/// The shared result types (#71): stable raw values, because they go into the report as they are.
@Suite("Check outcomes")
struct CheckOutcomeTests {
    @Test("Every check has a stable dotted ID, in run order")
    func checkIDs() {
        #expect(CheckID.allCases.map(\.rawValue) == [
            "device.facts", "usb.device", "usb.description", "usb.rates", "usb.capture", "usb.sweep",
            "network.discovery", "network.probes", "link.read", "link.dump", "link.watch", "link.rename",
        ])
    }

    @Test("Statuses are plain words")
    func statuses() {
        #expect(CheckStatus.allCases.map(\.rawValue) == ["passed", "failed", "skipped", "warning"])
    }

    @Test("An outcome round-trips through JSON with its reason and duration")
    func outcomeRoundTrips() throws {
        let outcome = CheckOutcome(id: .usbRates, status: .warning, reason: "rateNotRestored", durationMilliseconds: 812)
        let data = try JSONEncoder().encode(outcome)
        #expect(try JSONDecoder().decode(CheckOutcome.self, from: data) == outcome)
        let json = String(decoding: data, as: UTF8.self)
        #expect(json.contains("\"usb.rates\""))
        #expect(json.contains("\"warning\""))
    }

    @Test("An outcome without a reason or a duration leaves them out")
    func outcomeWithoutOptionals() throws {
        let outcome = CheckOutcome(id: .deviceFacts, status: .passed)
        #expect(outcome.reason == nil && outcome.durationMilliseconds == nil)
        let decoded = try JSONDecoder().decode(CheckOutcome.self, from: JSONEncoder().encode(outcome))
        #expect(decoded == outcome)
    }
}
