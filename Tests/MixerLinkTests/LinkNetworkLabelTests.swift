#if canImport(Network)
import Foundation
@testable import MixerLink
import OSC
import Synchronization
import Testing

/// The network a Link names when Find Mixers gave it none, as after a relaunch (#118): the one its connection uses.
@Suite("Mixer Link names the network its connection uses (#118)")
@MainActor
struct LinkNetworkLabelTests {
    nonisolated static let wifi = NetworkInterface(name: "en0", kind: .wifi, address: "10.0.0.3", netmask: "255.255.255.0", label: "Wi-Fi")
    nonisolated static let ethernet = NetworkInterface(name: "en2", kind: .wiredEthernet, address: "10.0.0.2", netmask: "255.255.255.0",
                                                       label: "USB Ethernet")
    nonisolated static let other = NetworkInterface(name: "en5", kind: .other, address: "10.0.0.4", netmask: "255.255.255.0",
                                                    label: "Other network")

    func driver(on network: NetworkInterface?) -> FakeMixerDriver {
        var state = FakeMixerDriver.State()
        state.network = network
        return FakeMixerDriver(state)
    }

    func link(_ driver: FakeMixerDriver) -> MixerLinkController {
        MixerLinkController(renewEvery: .milliseconds(20), makeDriver: { _, _ in driver }, listsInterface: { $0 == "en2" })
    }

    func label(_ link: MixerLinkController) -> String? {
        if case .up(_, let path) = link.status { path.networkLabel } else { nil }
    }

    /// Waits until the Link has read its network at least once more: the second renewal from now starts after the first
    /// one's read.
    func anotherRead(_ driver: FakeMixerDriver) async {
        let before = driver.state.withLock { $0.renewals }
        #expect(await eventually { driver.state.withLock { $0.renewals } >= before + 2 })
    }

    @Test("A Link to a remembered address names the network its connection uses once it's up, and is still held to none")
    func rememberedAddressNamesItsNetwork() async {
        let link = link(driver(on: Self.wifi))
        var connected = 0
        link.onConnected = { _ in connected += 1 }

        await link.connect(to: "10.0.0.20", usbChannelCount: 0)

        #expect(await eventually { label(link) == "Wi-Fi" }, "\(link.status)")
        #expect(link.status.settingsText { _ in "" } == "Connected to an X Air · FOH (XR18) · Wi-Fi")
        #expect(link.interfaceName == nil, "named, not held to it")
        #expect(connected == 1, "a label is not a new connection")
    }

    @Test("A Link whose network can't be read, or is an Other network, names none", arguments: [nil, LinkNetworkLabelTests.other] as [NetworkInterface?])
    func unreadableOrOtherNamesNone(network: NetworkInterface?) async {
        let driver = driver(on: network)
        let link = link(driver)

        await link.connect(to: "10.0.0.20", usbChannelCount: 0)
        await anotherRead(driver)

        #expect(link.identity != nil)
        #expect(label(link) == nil)
    }

    @Test("The label Find Mixers gave stays, whatever is read from the connection",
          arguments: [nil, LinkNetworkLabelTests.other, LinkNetworkLabelTests.wifi] as [NetworkInterface?])
    func findMixersLabelStays(network: NetworkInterface?) async {
        let driver = driver(on: network)
        let link = link(driver)

        await link.connect(to: "10.0.0.20", on: Self.ethernet, usbChannelCount: 0)
        await anotherRead(driver)

        #expect(label(link) == "USB Ethernet")
        #expect(link.interfaceName == "en2")
    }

    @Test("When the connection moves to another network, the label follows it, and clears when the new one can't be read")
    func labelFollowsTheConnection() async {
        let driver = driver(on: Self.wifi)
        let link = link(driver)
        await link.connect(to: "10.0.0.20", usbChannelCount: 0)
        #expect(await eventually { label(link) == "Wi-Fi" })

        driver.state.withLock { $0.network = Self.ethernet }
        #expect(await eventually { label(link) == "USB Ethernet" })

        driver.state.withLock { $0.network = nil }
        #expect(await eventually { link.identity != nil && label(link) == nil })
    }

    @Test("A Link that went down and comes back never shows the network it had before")
    func labelIsForgottenWhenDown() async {
        let driver = driver(on: Self.wifi)
        let link = link(driver)
        await link.connect(to: "10.0.0.20", usbChannelCount: 0)
        #expect(await eventually { label(link) == "Wi-Fi" })

        driver.state.withLock { $0.problem = .noReply(host: "10.0.0.20") }
        #expect(await eventually { link.identity == nil })
        // It comes back, and its network isn't read yet.
        driver.state.withLock { ($0.problem, $0.holdsNetwork) = (nil, true) }
        #expect(await eventually { link.identity != nil })
        #expect(label(link) == nil)

        driver.state.withLock { ($0.network, $0.holdsNetwork) = (Self.ethernet, false) }
        #expect(await eventually { label(link) == "USB Ethernet" })
    }

    @Test("When a rebuild drops the network Find Mixers gave, the Link names the one it's on instead")
    func droppedNetworkIsReplacedByTheOneInUse() async throws {
        let driver = driver(on: Self.ethernet)
        let bindings = Mutex<[LinkBinding?]>([])
        let link = MixerLinkController(renewEvery: .milliseconds(20), makeDriver: { endpoint, _ in
            bindings.withLock { $0.append(endpoint.binding) }
            return driver
        }, listsInterface: { $0 == "en2" })
        await link.connect(to: "10.0.0.20", on: Self.ethernet, usbChannelCount: 0)
        await anotherRead(driver)
        let binding = try #require(bindings.withLock { $0.last ?? nil })

        // Unplugged, and the connection rebuilt unbound, on Wi-Fi.
        driver.state.withLock { $0.network = Self.wifi }
        binding.record(nil)

        #expect(await eventually { label(link) == "Wi-Fi" }, "\(link.status)")
        #expect(link.interfaceName == nil)
    }

    @Test("Detection tells the network of the driver it found; none before that")
    func detectionTellsTheFoundDriversNetwork() async throws {
        let driver = driver(on: Self.wifi)
        let detecting = DetectingMixerDriver(endpoint: MixerEndpoint(host: "10.0.0.20"), timeout: .seconds(1)) { _, _, _ in driver }
        #expect(await detecting.linkNetwork() == nil)

        _ = try await detecting.identify()

        #expect(await detecting.linkNetwork() == Self.wifi)
    }

    @Test("A ready connection tells the device's address on it, which is no new session (#89); a dropped one tells none")
    func connectionTellsItsLocalAddress() async throws {
        let mixer = try await FakeXAirMixer()
        let client = OSCUDPClient(endpoint: MixerEndpoint(host: "127.0.0.1", port: mixer.port))
        #expect(await client.localAddress == nil, "not connected yet")
        _ = try await client.request(OSCMessage("/xinfo"), timeout: Loopback.replyTimeout)
        let session = await client.session

        #expect(await client.localAddress == "127.0.0.1")
        #expect(await client.session == session)

        await client.receiveFailed()
        #expect(await client.localAddress == nil)
    }
}
#endif
