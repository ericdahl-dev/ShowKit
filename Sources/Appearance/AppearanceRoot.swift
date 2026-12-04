#if canImport(SwiftUI)
import SwiftUI

extension AppearanceMode {
    /// Dark forces the dark scheme and Sunlight the light one; System follows the device.
    public var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .dark: .dark
        case .sunlight: .light
        }
    }
}

/// The stored Appearance choice, for a view: reads and writes the same setting as `AppearanceMode.load` and `save`,
/// and redraws the view when it changes. `$mode` is a binding for a picker.
///
///     @AppearanceSetting private var mode
@propertyWrapper
public struct AppearanceSetting: DynamicProperty {
    @AppStorage private var stored: AppearanceMode

    /// `store` is the defaults to use; nil is the standard ones.
    public init(store: UserDefaults? = nil) {
        _stored = AppStorage(wrappedValue: .system, AppearanceMode.storageKey, store: store)
    }

    public var wrappedValue: AppearanceMode {
        get { stored }
        nonmutating set { stored = newValue }
    }

    public var projectedValue: Binding<AppearanceMode> { $stored }
}

/// Applies an appearance to a window, screen or sheet: the environment value, the color scheme and, in Dark and
/// Sunlight, the background.
public struct AppearanceRoot: ViewModifier {
    let mode: AppearanceMode
    let systemScheme: ColorScheme?

    /// `systemScheme` is the scheme System uses: nil follows the device (e.g. a fixed `.light` for screenshots).
    public init(mode: AppearanceMode, systemScheme: ColorScheme? = nil) {
        self.mode = mode
        self.systemScheme = systemScheme
    }

    public func body(content: Content) -> some View {
        content
            .environment(\.appearanceMode, mode)
            .preferredColorScheme(mode == .system ? systemScheme : mode.colorScheme)
            .background {
                if mode != .system { Color(Palette.background(mode)).ignoresSafeArea() }
            }
    }
}

/// `AppearanceRoot` with the stored choice, followed as it changes.
private struct StoredAppearanceRoot: ViewModifier {
    @AppearanceSetting private var mode

    func body(content: Content) -> some View {
        content.modifier(AppearanceRoot(mode: mode))
    }
}

extension View {
    /// Applies `mode` to this window, screen or sheet. See `AppearanceRoot`.
    public func appearanceRoot(_ mode: AppearanceMode, systemScheme: ColorScheme? = nil) -> some View {
        modifier(AppearanceRoot(mode: mode, systemScheme: systemScheme))
    }

    /// Applies the stored choice (`AppearanceSetting`) to this window, screen or sheet, and follows it as it changes.
    public func appearanceRoot() -> some View {
        modifier(StoredAppearanceRoot())
    }
}
#endif
