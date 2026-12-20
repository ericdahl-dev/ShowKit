import Foundation
import Testing

@testable import MixerDiagnostics

/// The checks Mixer Check's data collector runs (#71, stack 3): their order and raw values are settled before report v1
/// ships, because a raw value added later would make an older strict decoder throw.
@Suite("Check IDs and skip reasons")
struct CheckIDOrderTests {
    @Test("The checks run in this order, with these raw values")
    func order() {
        let expected: [(CheckID, String)] = [
            (.deviceFacts, "device.facts"),
            (.usbDevice, "usb.device"),
            (.usbDescription, "usb.description"),
            (.usbRates, "usb.rates"),
            (.usbCapture, "usb.capture"),
            (.usbSweep, "usb.sweep"),
            (.networkDiscovery, "network.discovery"),
            (.networkProbes, "network.probes"),
            (.linkRead, "link.read"),
            (.linkDump, "link.dump"),
            (.linkWatch, "link.watch"),
            (.linkRename, "link.rename"),
        ]
        #expect(CheckID.allCases == expected.map(\.0))
        for (id, raw) in expected {
            #expect(id.rawValue == raw)
            #expect(CheckID(rawValue: raw) == id)
        }
    }

    @Test("Every raw value is unique")
    func unique() {
        #expect(Set(CheckID.allCases.map(\.rawValue)).count == CheckID.allCases.count)
    }

    @Test("A check this release doesn't have yet is skipped with the reason notAvailable")
    func notAvailable() throws {
        #expect(SkipReason.notAvailable.rawValue == "notAvailable")
        #expect(CheckID.notAvailableYet == [.linkDump, .linkWatch])
        for id in CheckID.notAvailableYet {
            let outcome = CheckOutcome.notAvailable(id)
            #expect(outcome == CheckOutcome(id: id, status: .skipped, reason: "notAvailable"))
            let json = String(decoding: try JSONEncoder().encode(outcome), as: UTF8.self)
            #expect(json.contains("\"notAvailable\""))
        }
    }
}
