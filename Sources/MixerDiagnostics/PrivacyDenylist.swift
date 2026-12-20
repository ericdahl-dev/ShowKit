// The privacy denylist (#71): addresses whose values never reach Mixer Check's report. Masking keeps a value's shape;
// these are dropped whole, because what they hold (a Wi-Fi name, a key, an address setting) is private in any shape.
// Matching is on whole path segments or dotted parts, in any case, so `keysrc` (a dynamics key source) passes.

/// Which addresses are dropped from the report rather than masked.
public enum PrivacyDenylist {
    /// OSC path segments that name network or secret data, on any Mixer.
    public static let sensitiveSegments: Set<String> = [
        "ip", "addr", "mask", "gateway", "dns", "ssid", "key", "pass", "password", "psk", "mac", "serial",
    ]

    /// Segments that make a WING `/cfg/…` node a network node.
    public static let wingNetworkSegments: Set<String> = ["net", "network", "lan", "wlan", "wifi", "eth", "ethernet"]

    /// Dotted parts that make a Soundcraft Ui key sensitive.
    public static let uiSensitiveParts: Set<String> = [
        "ssid", "wifi", "wlan", "pass", "pwd", "key", "ip", "mask", "gateway", "mac",
    ]

    /// Pieces that make a Soundcraft Ui key part sensitive even inside a longer part, such as `wifiPassword`. Only
    /// pieces that never occur in an audio parameter's name. `network` and `devicename` cover `settings.network` and
    /// `misc.devicename`.
    public static let uiSensitivePieces = ["ssid", "wifi", "wlan", "passw", "pwd", "network", "devicename"]

    /// Whether an OSC address is denied: anything under Behringer's `/-prefs`, any path with a sensitive segment, and
    /// WING `/cfg` network nodes. The leading slash is optional (X32 `/node` replies have none).
    public static func isDenied(oscAddress address: String) -> Bool {
        let segments = address.split(separator: "/").map { $0.lowercased() }
        guard let first = segments.first else { return false }
        if first == "-prefs" { return true }
        if segments.contains(where: sensitiveSegments.contains) { return true }
        return first == "cfg" && segments.contains(where: wingNetworkSegments.contains)
    }

    /// Whether a Soundcraft Ui key is denied: any dotted part that names network or secret data.
    public static func isDenied(uiKey key: String) -> Bool {
        key.split(separator: ".").map { $0.lowercased() }.contains { part in
            uiSensitiveParts.contains(part) || uiSensitivePieces.contains(where: part.contains)
        }
    }

    /// Whether an address is denied by either rule, for an address whose protocol isn't known.
    public static func isDenied(_ address: String) -> Bool {
        isDenied(oscAddress: address) || isDenied(uiKey: address)
    }
}
