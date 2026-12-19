// Whether a model has a USB-C port, from its model identifier alone (#71). A fixed table, so a model it doesn't know
// gives nil rather than a guess: a new iPhone shows up as "unknown" in the report until it is added here.
//
// The connectors are as Apple's "Identify your iPhone model" and "Identify your iPad model" pages give them (USB-C on
// the iPhone 15 and later, the iPad Pro from 2018, the iPad Air from the 4th generation, the iPad mini from the 6th and
// the iPad from the 10th). Those pages list A-numbers; the model identifiers are the ones each model reports.

/// The USB-C table.
public enum USBCPorts {
    /// Whether the model with this identifier (such as "iPhone16,1", "iPad13,18" or "Mac14,2") has a USB-C port. Nil for
    /// an identifier this table doesn't know, including a Simulator's bare "arm64" or "x86_64".
    public static func hasUSBC(modelIdentifier: String) -> Bool? {
        guard let model = Model(modelIdentifier) else { return nil }
        switch model.family {
        case "iPhone": return iPhone(model)
        case "iPad": return iPad(model)
        default: return mac(model)
        }
    }

    /// An identifier split into its family name and its two numbers: "iPhone16,1" is ("iPhone", 16, 1).
    struct Model {
        let family: String
        let major: Int
        let minor: Int

        init?(_ identifier: String) {
            guard let digits = identifier.firstIndex(where: \.isNumber) else { return nil }
            let numbers = identifier[digits...].split(separator: ",", omittingEmptySubsequences: false)
            guard numbers.count == 2, let major = Int(numbers[0]), let minor = Int(numbers[1]) else { return nil }
            family = String(identifier[..<digits])
            self.major = major
            self.minor = minor
        }
    }

    /// iPhones with USB-C: the 15 and 15 Plus (15,4 and 15,5), the 15 Pro (16,x), the 16 family and 16e (17,x) and the
    /// 17 family and Air (18,1 to 18,4) and the 17e (18,5). Every iPhone before them has Lightning (or the older dock connector).
    private static let usbCPhones: [Int: Set<Int>] = [15: [4, 5], 16: [1, 2], 17: [1, 2, 3, 4, 5], 18: [1, 2, 3, 4, 5]]

    private static func iPhone(_ model: Model) -> Bool? {
        if usbCPhones[model.major]?.contains(model.minor) == true { return true }
        if model.major >= 1, model.major <= 14 { return false }
        if model.major == 15, [2, 3].contains(model.minor) { return false }  // The 14 Pro and 14 Pro Max.
        return nil
    }

    /// iPads with USB-C: the iPad Pro from 2018 (8,x and on), the iPad Air 4th generation and later, the iPad mini 6th
    /// generation and later, and the iPad 10th generation and later. M5 iPad Pros and later aren't in the table yet.
    private static let usbCPads: [Int: Set<Int>] = [
        8: Set(1...12),
        13: [1, 2, 4, 5, 6, 7, 8, 9, 10, 11, 16, 17, 18, 19],
        14: [1, 2, 3, 4, 5, 6, 8, 9, 10, 11],
        15: [3, 4, 5, 6, 7, 8],
        16: [1, 2, 3, 4, 5, 6],
    ]

    private static func iPad(_ model: Model) -> Bool? {
        if usbCPads[model.major]?.contains(model.minor) == true { return true }
        // Every iPad before the 2018 iPad Pro, then the iPad mini 5, Air 3 and iPad 8 (11,x) and the iPad 9 (12,1 and 12,2).
        if model.major >= 1, model.major <= 7 { return false }
        if model.major == 11 { return false }
        if model.major == 12, [1, 2].contains(model.minor) { return false }
        return nil
    }

    /// The first model number with USB-C in each Mac family. Every Mac that runs macOS 26 is past it.
    private static let firstUSBCMac: [String: Int] = [
        "MacBook": 8,  // 12-inch MacBook, 2015.
        "MacBookAir": 8,  // 2018.
        "MacBookPro": 13,  // 2016.
        "Macmini": 8,  // 2018.
        "iMac": 18,  // 2017.
        "iMacPro": 1,  // 2017.
        "MacPro": 7,  // 2019.
        "Mac": 13,  // Apple silicon Macs named "MacNN,N", all with USB-C.
    ]

    private static func mac(_ model: Model) -> Bool? {
        guard let first = firstUSBCMac[model.family], model.major >= 1 else { return nil }
        if model.family == "Mac" { return model.major >= first ? true : nil }
        return model.major >= first
    }
}
