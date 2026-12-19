#if os(iOS) || os(macOS)
import Darwin
import Foundation
import MixerDiagnostics

/// The device facts of the iPhone, iPad or Mac Mixer Check runs on (#71).
///
/// The model identifier comes from `uname().machine` on iOS (the simulated model's, from `SIMULATOR_MODEL_IDENTIFIER`,
/// in the Simulator) and from `sysctlbyname("hw.model")` on the Mac; the OS version from `ProcessInfo`. Nothing here
/// touches UIKit, so it needs no main actor: on iOS the platform comes from the identifier's family.
public struct LiveDeviceFacts: DeviceFactsSource {
    public init() {}

    public func deviceFacts() -> DeviceFacts {
        let model = Self.modelIdentifier()
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return DeviceFacts(platform: Self.platform(of: model), modelIdentifier: model,
                           osVersion: DeviceFacts.osVersion(major: version.majorVersion, minor: version.minorVersion,
                                                            patch: version.patchVersion))
    }

    #if os(macOS)
    static func modelIdentifier() -> String { sysctlString("hw.model") ?? "" }

    static func platform(of model: String) -> DevicePlatform { .mac }

    /// A string sysctl value, such as "hw.model"; nil when it can't be read.
    static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return nil }
        let value = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        return value.isEmpty ? nil : value
    }
    #else
    static func modelIdentifier() -> String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"], !simulated.isEmpty {
            return simulated
        }
        var info = utsname()
        guard uname(&info) == 0 else { return "" }
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// The identifier's family ("iPhone", "iPad"; a Mac's when an iPad app runs on a Mac). An identifier of no known
    /// family is reported as an iPhone, the most common case, and its identifier is in the report as it is.
    static func platform(of model: String) -> DevicePlatform { DevicePlatform(modelIdentifier: model) ?? .iPhone }
    #endif
}
#endif
