import Testing
@testable import Telemetry

/// mixer_feature_used (#97): which Mixer Link feature was used, from a closed list.
@Suite("Mixer feature telemetry")
struct MixerFeatureTelemetryTests {
    @Test("mixer_feature_used carries exactly its feature",
          arguments: [(MixerFeature.channelNames, "channel_names"), (.autoGain, "auto_gain"), (.autoGainUndo, "auto_gain_undo"),
                      (.routingCheck, "routing_check"), (.sceneMarker, "scene_marker"), (.sameFamilyCheck, "same_family_check")])
    func properties(feature: MixerFeature, sent: String) {
        let event = TelemetryEvent.mixerFeatureUsed(feature: feature)
        #expect(event.name == "mixer_feature_used")
        #expect(event.properties == ["feature": .string(sent)])
    }

    @Test("The features are a closed list")
    func closedList() {
        #expect(MixerFeature.allCases.map(\.rawValue) == [
            "channel_names", "auto_gain", "auto_gain_undo", "routing_check", "scene_marker", "same_family_check",
        ])
    }
}
