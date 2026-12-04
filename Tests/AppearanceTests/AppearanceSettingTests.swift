import Foundation
import Testing

@testable import Appearance

/// The stored Appearance choice and its wording (#34). Both apps stored the choice before ShowKit owned it:
/// ShowRecorder through `AppearanceMode.save()` and SoundcheckPlayer through `@AppStorage("appearanceMode")`, each
/// writing the mode's raw value as a string. A choice saved that way must read back unchanged.
@Suite("Appearance setting")
struct AppearanceSettingTests {
    /// A fresh, empty defaults domain per test, removed afterward.
    private static func withDefaults(_ body: (UserDefaults) throws -> Void) rethrows {
        let name = "ShowKit.AppearanceSettingTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }

    @Test("A choice either app stored before ShowKit owned the setting reads back as the same choice", arguments: [
        ("system", AppearanceMode.system), ("dark", .dark), ("sunlight", .sunlight),
    ])
    func storedByTodaysApps(raw: String, mode: AppearanceMode) {
        Self.withDefaults { defaults in
            // Exactly what ShowRecorder 1.3 and SoundcheckPlayer write: the raw string under "appearanceMode".
            defaults.set(raw, forKey: "appearanceMode")
            #expect(AppearanceMode.load(from: defaults) == mode)
        }
    }

    @Test("Saving writes the same key and string the apps have always read, so an older build still finds it", arguments: AppearanceMode.allCases)
    func saveKeepsTheFormat(mode: AppearanceMode) {
        Self.withDefaults { defaults in
            mode.save(to: defaults)
            #expect(defaults.string(forKey: "appearanceMode") == mode.rawValue)
            #expect(AppearanceMode.load(from: defaults) == mode)
        }
    }

    @Test("Nothing stored, or a value no mode knows, is System")
    func missingOrUnknown() {
        Self.withDefaults { defaults in
            #expect(AppearanceMode.load(from: defaults) == .system)
            defaults.set("midnight", forKey: "appearanceMode")
            #expect(AppearanceMode.load(from: defaults) == .system)
        }
    }

    @Test("The stored values are the raw strings both apps used")
    func rawValues() {
        #expect(AppearanceMode.allCases.map(\.rawValue) == ["system", "dark", "sunlight"])
        #expect(AppearanceMode.storageKey == "appearanceMode")
    }

    @Test("Each mode has the name and footnote both apps showed in Settings")
    func wording() {
        #expect(AppearanceMode.system.title == "System")
        #expect(AppearanceMode.dark.title == "Dark")
        #expect(AppearanceMode.sunlight.title == "Sunlight")
        #expect(AppearanceMode.system.footnote == "Follows the device's light or dark setting.")
        #expect(AppearanceMode.dark.footnote == "A dark screen for a dark room.")
        #expect(AppearanceMode.sunlight.footnote == "White background, black text and strong colors, for a bright stage or outdoors.")
    }
}

#if canImport(SwiftUI)
import SwiftUI

@Suite("Appearance setting in SwiftUI")
@MainActor
struct AppearanceSwiftUITests {
    @Test("Dark forces the dark scheme and Sunlight the light one; System follows the device")
    func colorSchemes() {
        #expect(AppearanceMode.system.colorScheme == nil)
        #expect(AppearanceMode.dark.colorScheme == .dark)
        #expect(AppearanceMode.sunlight.colorScheme == .light)
    }

    @Test("AppearanceSetting reads a choice SoundcheckPlayer's @AppStorage stored, and writes one AppearanceMode.load reads", arguments: [
        ("system", AppearanceMode.system), ("dark", .dark), ("sunlight", .sunlight),
    ])
    func settingRoundTrip(raw: String, mode: AppearanceMode) {
        let name = "ShowKit.AppearanceSwiftUITests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        // What SoundcheckPlayer's `@AppStorage("appearanceMode") var mode: AppearanceMode` wrote.
        AppStorage<AppearanceMode>(wrappedValue: .system, "appearanceMode", store: defaults).wrappedValue = mode
        #expect(defaults.string(forKey: "appearanceMode") == raw)
        let setting = AppearanceSetting(store: defaults)
        #expect(setting.wrappedValue == mode)

        let other = AppearanceMode.allCases.first { $0 != mode }!
        setting.wrappedValue = other
        #expect(AppearanceMode.load(from: defaults) == other)
        #expect(defaults.string(forKey: "appearanceMode") == other.rawValue)
    }
}
#endif
