import Testing
@testable import Telemetry

/// mixer_link_failed (#97): why a Mixer Link connect failed, as one of a closed list of reasons. Never the address,
/// the Mixer's name or a problem's message.
@Suite("Mixer Link failed telemetry")
struct MixerLinkFailedTelemetryTests {
    @Test("mixer_link_failed carries exactly its reason",
          arguments: [(MixerLinkFailureReason.timeout, "timeout"), (.noMixerFound, "no_mixer_found"), (.refused, "refused"),
                      (.wrongFamily, "wrong_family"), (.networkUnavailable, "network_unavailable"), (.other, "other")])
    func properties(reason: MixerLinkFailureReason, sent: String) {
        let event = TelemetryEvent.mixerLinkFailed(reason: reason)
        #expect(event.name == "mixer_link_failed")
        #expect(event.properties == ["reason": .string(sent)])
    }

    @Test("The reasons are a closed list")
    func closedList() {
        #expect(MixerLinkFailureReason.allCases.map(\.rawValue) == [
            "timeout", "no_mixer_found", "refused", "wrong_family", "network_unavailable", "other",
        ])
    }
}
