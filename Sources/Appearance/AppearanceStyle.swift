#if canImport(SwiftUI)
import SwiftUI

extension Color {
    public init(_ rgb: RGB) { self.init(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue, opacity: 1) }
}

private struct AppearanceModeKey: EnvironmentKey {
    static let defaultValue = AppearanceMode.system
}

extension EnvironmentValues {
    /// Which appearance the app is in: System, Dark (dark room) or Sunlight (high contrast).
    public var appearanceMode: AppearanceMode {
        get { self[AppearanceModeKey.self] }
        set { self[AppearanceModeKey.self] = newValue }
    }
}

/// Secondary text: the system's gray, or a stronger gray (7:1 or more) in Dark and Sunlight.
public struct SecondaryText: ViewModifier {
    @Environment(\.appearanceMode) private var mode

    public init() {}

    public func body(content: Content) -> some View {
        if mode == .system {
            content.foregroundStyle(.secondary)
        } else {
            content.foregroundStyle(Color(Palette.secondaryText(mode)))
        }
    }
}

extension View {
    public func secondaryText() -> some View { modifier(SecondaryText()) }
}
#endif
