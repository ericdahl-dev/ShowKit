// The device facts check (#71): which iPhone, iPad or Mac this is. Most USB trouble on an iPhone or iPad starts with
// the port (a Lightning device needs Apple's camera adapter and power), so the report says which one it has. The facts
// come through `DeviceFactsSource`, so the check and its tests need no device; the live source is in the Apple module.

/// The kind of device Mixer Check runs on.
public enum DevicePlatform: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case iPhone
    case iPad
    case mac

    /// The platform a model identifier's family names: "iPhone16,1" an iPhone, "iPad13,18" an iPad, and a Mac family
    /// ("Mac14,2", "MacBookPro18,3", "Macmini9,1", "iMac24,1", or a virtual Mac's "VirtualMac2,1") a Mac. Nil for any
    /// other, including a Simulator's bare "arm64".
    public init?(modelIdentifier: String) {
        guard let digits = modelIdentifier.firstIndex(where: \.isNumber) else { return nil }
        let family = modelIdentifier[..<digits]
        if family == "iPhone" {
            self = .iPhone
        } else if family == "iPad" {
            self = .iPad
        } else if family.contains("Mac") || family.contains("mac") {
            self = .mac
        } else {
            return nil
        }
    }
}

/// This device, as the report shows it.
public struct DeviceFacts: Sendable, Equatable, Codable {
    public var platform: DevicePlatform
    /// Apple's model identifier, such as "iPhone16,1" or "Mac14,2". In the Simulator, the simulated model's.
    public var modelIdentifier: String
    /// The OS version, such as "26.2".
    public var osVersion: String
    /// Whether it has a USB-C port; nil when the model isn't one `USBCPorts` knows.
    public var hasUSBC: Bool?

    public init(platform: DevicePlatform, modelIdentifier: String, osVersion: String, hasUSBC: Bool?) {
        self.platform = platform
        self.modelIdentifier = modelIdentifier
        self.osVersion = osVersion
        self.hasUSBC = hasUSBC
    }

    /// An OS version as the report shows it: "26.2", with the patch only when there is one ("26.1.3").
    public static func osVersion(major: Int, minor: Int, patch: Int) -> String {
        patch > 0 ? "\(major).\(minor).\(patch)" : "\(major).\(minor)"
    }

    /// Facts with the port looked up from the model identifier.
    public init(platform: DevicePlatform, modelIdentifier: String, osVersion: String) {
        self.init(platform: platform, modelIdentifier: modelIdentifier, osVersion: osVersion,
                  hasUSBC: USBCPorts.hasUSBC(modelIdentifier: modelIdentifier))
    }
}

/// Where the device facts come from: the live device in the app, fixed facts in tests and previews.
public protocol DeviceFactsSource: Sendable {
    func deviceFacts() -> DeviceFacts
}

/// Device facts given up front, for tests and previews.
public struct FixedDeviceFacts: DeviceFactsSource {
    public let facts: DeviceFacts

    public init(_ facts: DeviceFacts) {
        self.facts = facts
    }

    public func deviceFacts() -> DeviceFacts { facts }
}
