import Foundation
import Testing

@testable import MixerDiagnostics

/// Device facts (#71): whether this iPhone, iPad or Mac has a USB-C port, from its model identifier alone.
@Suite("Device facts")
struct DeviceFactsTests {
    @Test("iPhones from the iPhone 15 on have USB-C", arguments: [
        "iPhone15,4", "iPhone15,5", "iPhone16,1", "iPhone16,2",
        "iPhone17,1", "iPhone17,2", "iPhone17,3", "iPhone17,4", "iPhone17,5",
        "iPhone18,1", "iPhone18,2", "iPhone18,3", "iPhone18,4", "iPhone18,5",
    ])
    func usbCPhones(_ model: String) {
        #expect(USBCPorts.hasUSBC(modelIdentifier: model) == true)
    }

    @Test("iPhones before the iPhone 15 have Lightning", arguments: [
        "iPhone15,2", "iPhone15,3", "iPhone14,7", "iPhone14,6", "iPhone12,1", "iPhone10,3", "iPhone5,1",
    ])
    func lightningPhones(_ model: String) {
        #expect(USBCPorts.hasUSBC(modelIdentifier: model) == false)
    }

    @Test("iPads with USB-C, from the 2018 iPad Pro on", arguments: [
        "iPad8,1", "iPad8,12", "iPad13,1", "iPad13,18", "iPad14,1", "iPad14,8", "iPad15,7", "iPad16,3", "iPad16,6",
    ])
    func usbCPads(_ model: String) {
        #expect(USBCPorts.hasUSBC(modelIdentifier: model) == true)
    }

    @Test("iPads with Lightning", arguments: ["iPad12,1", "iPad12,2", "iPad11,6", "iPad11,3", "iPad11,1", "iPad7,11", "iPad6,3"])
    func lightningPads(_ model: String) {
        #expect(USBCPorts.hasUSBC(modelIdentifier: model) == false)
    }

    @Test("Macs that run macOS 26 all have USB-C", arguments: [
        "Mac14,2", "Mac16,10", "MacBookAir10,1", "MacBookPro16,1", "MacBookPro18,3", "Macmini9,1", "iMac20,1", "iMac21,1", "MacPro7,1",
    ])
    func usbCMacs(_ model: String) {
        #expect(USBCPorts.hasUSBC(modelIdentifier: model) == true)
    }

    @Test("Macs from before USB-C have none", arguments: ["MacBookPro12,1", "MacBookAir7,2", "Macmini7,1", "iMac17,1", "MacPro6,1"])
    func olderMacs(_ model: String) {
        #expect(USBCPorts.hasUSBC(modelIdentifier: model) == false)
    }

    @Test("An unknown model gives nil, never a guess", arguments: [
        "", "arm64", "x86_64", "iPhone99,1", "iPhone18,9", "iPad99,1", "iPad13,99", "Mac", "iPod9,1", "Watch7,1", "iPhone", "iPhone16",
        "iPhone16,x",
    ])
    func unknown(_ model: String) {
        #expect(USBCPorts.hasUSBC(modelIdentifier: model) == nil)
    }

    @Test("Facts made from a model identifier look up the port")
    func factsLookUpThePort() {
        let facts = DeviceFacts(platform: .iPhone, modelIdentifier: "iPhone16,1", osVersion: "26.2")
        #expect(facts.hasUSBC == true)
        #expect(DeviceFacts(platform: .iPad, modelIdentifier: "iPad99,1", osVersion: "26.2").hasUSBC == nil)
    }

    @Test("Facts round-trip through JSON with stable platform names")
    func factsRoundTrip() throws {
        #expect(DevicePlatform.allCases.map(\.rawValue) == ["iPhone", "iPad", "mac"])
        let facts = DeviceFacts(platform: .mac, modelIdentifier: "Mac14,2", osVersion: "26.1", hasUSBC: true)
        #expect(try JSONDecoder().decode(DeviceFacts.self, from: JSONEncoder().encode(facts)) == facts)
    }

    @Test("A fixed source gives the facts it was made with")
    func fixedSource() {
        let facts = DeviceFacts(platform: .iPad, modelIdentifier: "iPad13,18", osVersion: "26.0")
        let source: any DeviceFactsSource = FixedDeviceFacts(facts)
        #expect(source.deviceFacts() == facts)
    }
}
