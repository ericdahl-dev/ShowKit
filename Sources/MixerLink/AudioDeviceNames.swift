// Pure: no Apple framework, so it builds and tests on Linux too. Kept next to `MixerFamily(audioInterfaceName:)`
// (MixerFamily.swift), whose names it covers.
import Telemetry

extension TelemetryAudioDevice {
    /// The token take_started sends for the Ready USB audio device named `name` (#97). Unlike
    /// `MixerFamily(audioInterfaceName:)`, which looks for a Mixer's name anywhere in it, the whole name must have one of
    /// the shapes below, word for word, so a device the operator renamed ("Eric's XR18") is `other` and nothing typed is
    /// ever sent. Only printable ASCII is read; any other character makes it `other`. The names are those MixerFamily
    /// reads as Mixers, plus common interfaces and the built-in microphones, as the system names them; a model number
    /// may be any short code with a digit ("2i2", "900NXS2"). A second device of a kind may end in " #2", as the Mac
    /// names it.
    public init(audioInterfaceName name: String) {
        self = AudioDeviceNames.token(for: name) ?? .other
    }
}

enum AudioDeviceNames {
    /// One word of a name's shape.
    enum Slot {
        /// One of these words.
        case word(Set<String>)
        /// One of these words, or nothing.
        case optional(Set<String>)
        /// A model number: 1 to 8 of A-Z, 0-9 and "+", with at least one digit; or one of these words.
        case code(or: Set<String> = [])
        /// A model number, or nothing.
        case optionalCode
        /// `prefix` followed by a model number in the same word ("DJM-A9", "UMC1820"), or by 1 to 3 digits only.
        case prefixed(String, digitsOnly: Bool = false)
    }

    /// Each token's shapes, in the uppercase the name is compared in.
    static let shapes: [(TelemetryAudioDevice, [[Slot]])] = [
        // The Mixers `MixerFamily(audioInterfaceName:)` reads: "X18/XR18" is how an XR18 shows on the Mac.
        (.xr18, [[.word(["X18/XR18", "XR18", "X18"])]]),
        (.mr18, [[.word(["MR18"])]]),
        (.xUSB, [[.word(["X-USB"])]]),
        (.xLive, [[.word(["X-LIVE"])]]),
        (.dn32USB, [[.word(["DN32-USB"])]]),
        (.dn32Live, [[.word(["DN32-LIVE"])]]),
        (.x32, [[.word(["X32"])]]),
        (.m32, [[.word(["M32"])]]),
        (.wing, [[.word(["WING"])]]),
        // Common interfaces and DJ mixers.
        (.pioneerDJM, [[.optional(["PIONEER"]), .prefixed("DJM-")]]),
        (.focusrite, [
            [.optional(["FOCUSRITE"]), .word(focusriteSeries), .code(or: ["SOLO"]), .optional(["USB"])],
            [.optional(["FOCUSRITE"]), .word(focusriteSeries), .code(or: ["SOLO"]), .code(), .word(["GEN"])],
        ]),
        (.behringerUMC, [[.optional(["BEHRINGER"]), .prefixed("UMC"), .optionalCode]]),
        (.audient, [
            [.optional(["AUDIENT"]), .prefixed("EVO", digitsOnly: true)],
            [.optional(["AUDIENT"]), .prefixed("ID", digitsOnly: true)],
        ]),
        (.motu, [[.word(["MOTU"]), .code()]]),
        // The device's own microphone.
        (.builtIn, [
            [.word(["IPHONE", "IPAD", "IMAC", "BUILT-IN"]), .word(["MICROPHONE"])],
            [.word(["MACBOOK"]), .optional(["PRO", "AIR"]), .word(["MICROPHONE"])],
        ]),
        // ShowRecorder's Demo signal: "Demo signal (18 channels)".
        (.demo, [[.word(["DEMO"]), .word(["SIGNAL"]), .prefixed("(", digitsOnly: true), .word(["CHANNELS)"])]]),
    ]

    static let focusriteSeries: Set<String> = ["SCARLETT", "CLARETT", "CLARETT+", "SAFFIRE", "VOCASTER"]

    /// The longest name read: real ones are far shorter.
    static let maxLength = 48

    static func token(for name: String) -> TelemetryAudioDevice? {
        guard let words = words(of: name) else { return nil }
        return shapes.first { _, shapes in shapes.contains { matches(words[...], $0[...]) } }?.0
    }

    /// The name's words, uppercased, without a trailing " #2"; nil when it isn't printable ASCII, is too long, or has
    /// an empty word (two spaces in a row).
    static func words(of name: String) -> [String]? {
        let padding = " \t\r\n".unicodeScalars
        var scalars = Array(name.unicodeScalars)
        while let first = scalars.first, padding.contains(first) { scalars.removeFirst() }
        while let last = scalars.last, padding.contains(last) { scalars.removeLast() }
        guard !scalars.isEmpty, scalars.count <= maxLength, scalars.allSatisfy({ (0x20...0x7E).contains($0.value) }) else {
            return nil
        }
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        var text = String(view).uppercased()
        // " #2": the Mac's second device of a kind.
        if let hash = text.lastIndex(of: "#"), text[..<hash].hasSuffix(" ") {
            let number = text[text.index(after: hash)...]
            if (1...2).contains(number.count), number.allSatisfy(\.isASCIIDigit) {
                text = String(text[..<text.index(before: hash)])
            }
        }
        let words = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        return words.contains(where: \.isEmpty) ? nil : words
    }

    static func matches(_ words: ArraySlice<String>, _ slots: ArraySlice<Slot>) -> Bool {
        guard let slot = slots.first else { return words.isEmpty }
        let rest = slots.dropFirst()
        switch slot {
        case .optional(let options):
            if let word = words.first, options.contains(word), matches(words.dropFirst(), rest) { return true }
            return matches(words, rest)
        case .optionalCode:
            if let word = words.first, isCode(word), matches(words.dropFirst(), rest) { return true }
            return matches(words, rest)
        case .word(let options):
            guard let word = words.first, options.contains(word) else { return false }
            return matches(words.dropFirst(), rest)
        case .code(let options):
            guard let word = words.first, options.contains(word) || isCode(word) else { return false }
            return matches(words.dropFirst(), rest)
        case .prefixed(let prefix, let digitsOnly):
            guard let word = words.first, word.hasPrefix(prefix) else { return false }
            let tail = word.dropFirst(prefix.count)
            let ok = digitsOnly ? (1...3).contains(tail.count) && tail.allSatisfy(\.isASCIIDigit) : isCode(tail)
            return ok && matches(words.dropFirst(), rest)
        }
    }

    /// 1 to 8 of A-Z, 0-9 and "+", with at least one digit.
    static func isCode(_ word: some StringProtocol) -> Bool {
        (1...8).contains(word.count) && word.contains(where: \.isASCIIDigit)
            && word.allSatisfy { $0.isASCIIDigit || ("A"..."Z").contains($0) || $0 == "+" }
    }
}

extension Character {
    fileprivate var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}
