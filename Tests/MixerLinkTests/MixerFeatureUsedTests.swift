#if canImport(Network)
import AutoGain
import Foundation
import MixerLink
import Telemetry
import Testing

/// mixer_feature_used (#97): each Mixer Link feature is sent once per app session (one `MixerSession`), however often
/// it is used. The session sends the features that live in it (channel names from the Mixer, the #1018 check for
/// another Mixer of the same family); the app sends its own (auto-gain and its undo, the routing check, Markers on
/// scene changes) through `featureUsed(_:)`, the same once-only gate.
@MainActor
@Suite("Mixer feature telemetry")
struct MixerFeatureUsedTests {
    nonisolated static let twoXR18s = [
        FoundMixer(host: "10.0.0.20", identity: MixerIdentity(networkName: "FOH", model: "XR18", firmware: "1.22")),
        FoundMixer(host: "10.0.0.21", identity: MixerIdentity(networkName: "MON", model: "XR18", firmware: "1.22")),
    ]

    func session(_ driver: FakeMixerDriver = FakeMixerDriver(), checking: Bool = false, network: Bool = true,
                 sent: @escaping (TelemetryEvent) -> Void) -> MixerSession {
        let link = MixerLinkController(makeDriver: { _, _ in driver })
        let store = UserDefaults(suiteName: "MixerFeatureUsedTests-\(UUID().uuidString)")!
        store.set("10.0.0.20", forKey: "mixerAddress")
        let session = MixerSession(
            link: link, store: store,
            network: { network ? ScanRange(address: "10.0.0.2", netmask: "255.255.255.0") : nil },
            scan: { _ in Self.twoXR18s }, checksUSBMixer: { checking })
        session.sendEvent = sent
        return session
    }

    static func features(_ sent: [TelemetryEvent]) -> [MixerFeature] {
        sent.compactMap { if case .mixerFeatureUsed(let feature) = $0 { feature } else { nil } }
    }

    nonisolated static func named() -> FakeMixerDriver {
        var state = FakeMixerDriver.State()
        state.names = [1: "Kick", 2: "Snare"]
        return FakeMixerDriver(state)
    }

    @Test("Each feature the app reports is sent once, however often it is used", arguments: MixerFeature.allCases)
    func appFeatureOnce(feature: MixerFeature) {
        var sent: [TelemetryEvent] = []
        let session = session { sent.append($0) }
        session.featureUsed(feature)
        session.featureUsed(feature)
        session.featureUsed(feature)
        #expect(sent == [.mixerFeatureUsed(feature: feature)])
    }

    @Test("Every feature is sent once each, in the order first used")
    func everyFeatureOnce() {
        var sent: [TelemetryEvent] = []
        let session = session { sent.append($0) }
        for feature in MixerFeature.allCases + MixerFeature.allCases.reversed() { session.featureUsed(feature) }
        #expect(Self.features(sent) == MixerFeature.allCases)
    }

    @Test("Channel names read from the Mixer are sent once, though every new Link reads them again")
    func channelNamesOnce() async {
        var sent: [TelemetryEvent] = []
        let session = session(Self.named()) { sent.append($0) }
        await session.ready(interfaceName: "XR18", usbChannelCount: 18)
        await session.connect()
        await session.connect()
        session.featureUsed(.channelNames)
        #expect(Self.features(sent) == [.channelNames])
    }

    @Test("A Mixer with no channel names sends no channel_names")
    func noNamesNoFeature() async {
        var sent: [TelemetryEvent] = []
        let session = session(FakeMixerDriver()) { sent.append($0) }
        await session.ready(interfaceName: "XR18", usbChannelCount: 18)
        #expect(Self.features(sent).isEmpty)
    }

    @Test("Names from a Mixer of another family than the Ready one send no channel_names: the app doesn't use them")
    func otherFamilyNoNames() async {
        var state = FakeMixerDriver.State()
        state.identity = MixerIdentity(networkName: "FOH", model: "X32", firmware: "4.06")
        state.names = [1: "Kick"]
        var sent: [TelemetryEvent] = []
        let session = session(FakeMixerDriver(state)) { sent.append($0) }
        await session.ready(interfaceName: "XR18", usbChannelCount: 18)
        #expect(!Self.features(sent).contains(.channelNames))
    }

    @Test("The check for another Mixer of the same family is sent once when it asks the network, however many Links")
    func sameFamilyCheckOnce() async {
        var sent: [TelemetryEvent] = []
        let session = session(checking: true) { sent.append($0) }
        await session.ready(interfaceName: "XR18", usbChannelCount: 18)
        await session.connect()
        #expect(Self.features(sent) == [.sameFamilyCheck])
    }

    @Test("With the check off (the App Store build), or no network to ask, same_family_check isn't sent")
    func sameFamilyCheckOff() async {
        var sent: [TelemetryEvent] = []
        let off = session(checking: false) { sent.append($0) }
        await off.ready(interfaceName: "XR18", usbChannelCount: 18)
        let noNetwork = session(checking: true, network: false) { sent.append($0) }
        await noNetwork.ready(interfaceName: "XR18", usbChannelCount: 18)
        #expect(Self.features(sent).isEmpty)
    }

    @Test("A session the app hasn't wired sends nothing anywhere, as in SoundcheckPlayer")
    func unwiredSendsNothing() async {
        let link = MixerLinkController(makeDriver: { _, _ in Self.named() })
        let store = UserDefaults(suiteName: "MixerFeatureUsedTests-\(UUID().uuidString)")!
        store.set("10.0.0.20", forKey: "mixerAddress")
        let session = MixerSession(link: link, store: store, network: { nil })
        await session.ready(interfaceName: "XR18", usbChannelCount: 18)
        session.featureUsed(.autoGain)
        // Nothing to observe but that it doesn't crash: the default sendEvent does nothing.
        #expect(session.identity != nil)
    }
}
#endif
