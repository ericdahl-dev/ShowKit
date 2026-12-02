import Foundation
import TakeFile

/// A Show's `Show.json`: its name as in the folder, when it started and, once it is over, when it ended.
/// Written when the Show is created, in every Copy, so the open Show survives a crash or relaunch.
public struct ShowFile: Codable, Equatable, Sendable {
    public static let fileName = "Show.json"

    public var name: String
    public var startedAt: Date
    public var endedAt: Date?
    /// Where the Show is. Nil when none was given, and in Shows from before venues.
    public var venue: String?
    /// When the last Take ended. Nil while the Show has none, and in Shows from before this.
    public var lastTakeEndedAt: Date?
    /// The names typed for USB Channels, by number. Nil when there are none, and in Shows from before this.
    public var channelNames: [String: String]?
    /// True once a Drive Copy of the Show was created. Nil in Shows from before this, where it isn't known.
    public var driveCopyWritten: Bool?
    /// Gain changes made on the Mixer between Takes (#450). Nil when there are none, and in Shows from before this.
    public var gainChanges: [TakeMetadata.GainChange]?
    /// The number of the last Take started. A Drive only Take (#196) leaves no folder on the Device to count, so the
    /// next number comes from here too. Nil while the Show has none, and in Shows from before this.
    public var takes: Int?
    /// Fields from a newer ShowRecorder, kept from `read` to `write`. Nil in a Show this version wrote.
    public var unknownFields: UnknownFields?

    public init(name: String, startedAt: Date, endedAt: Date? = nil, venue: String? = nil, lastTakeEndedAt: Date? = nil,
                channelNames: [String: String]? = nil, driveCopyWritten: Bool? = nil,
                gainChanges: [TakeMetadata.GainChange]? = nil, takes: Int? = nil, unknownFields: UnknownFields? = nil) {
        self.name = name
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.venue = venue
        self.lastTakeEndedAt = lastTakeEndedAt
        self.channelNames = channelNames
        self.driveCopyWritten = driveCopyWritten
        self.gainChanges = gainChanges
        self.takes = takes
        self.unknownFields = unknownFields
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case name, startedAt, endedAt, venue, lastTakeEndedAt, channelNames, driveCopyWritten, gainChanges, takes
    }

    public func write(to showFolder: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(self)
        try (unknownFields?.merged(into: data) ?? data).write(to: showFolder.appending(path: Self.fileName), options: .atomic)
    }

    /// The file in `showFolder`, or nil when it is missing or can't be read.
    public static func read(from showFolder: URL) -> ShowFile? {
        guard let data = try? Data(contentsOf: showFolder.appending(path: fileName)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var file = try? decoder.decode(ShowFile.self, from: data) else { return nil }
        file.unknownFields = UnknownFields.find(in: data, known: Set(CodingKeys.allCases.map(\.rawValue)))
        return file
    }
}
