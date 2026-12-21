import Foundation
import TakeFile
import Testing

/// Take.json says each time the Drive was lost during the Take, and from where its audio is confirmed missing
/// (ShowRecorder #602). Old Takes have no such field; a newer version's fields are kept beside it (#529).
@Suite("Drive lost in Take.json")
struct DriveLostTests {
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "DriveLostTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Whole seconds: Take.json's ISO 8601 dates drop fractions.
    static let losses = [
        TakeMetadata.DriveLoss(at: Date(timeIntervalSince1970: 1_798_143_243), frame: 1_183_248, confirmedFrame: 1_080_000),
        TakeMetadata.DriveLoss(at: Date(timeIntervalSince1970: 1_798_143_900), frame: 32_725_000, confirmedFrame: 32_640_000),
    ]

    static func metadata() -> TakeMetadata {
        TakeMetadata(
            show: "2026-12-21 Show", take: 1, startedAt: Date(timeIntervalSince1970: 1_798_142_000), sampleRate: 48_000,
            timeReference: 0, usbChannels: [])
    }

    /// A Take.json as an earlier version wrote it: no driveLost.
    static let oldJSON = """
    {
      "show": "Friday", "take": 1, "startedAt": "2026-10-06T20:00:00Z", "sampleRate": 48000, "timeReference": 0,
      "usbChannels": [], "gaps": [{"copy": "drive", "start": 100, "end": 200}], "abandonedCopies": ["drive"]
    }
    """

    func savedJSON() throws -> [String: Any] {
        let data = try Data(contentsOf: folder.appending(path: TakeMetadata.fileName))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("Two Drive losses survive Take.json, in order, as at, frame and confirmedFrame")
    func roundTrip() throws {
        var take = Self.metadata()
        take.driveLost = Self.losses
        try take.write(to: folder)

        #expect(try TakeMetadata.read(fromTakeFolder: folder).driveLost == Self.losses)
        let saved = try #require(try savedJSON()["driveLost"] as? [[String: Any]])
        #expect(saved.count == 2)
        #expect(saved.first?["at"] as? String == "2026-12-24T20:14:03Z")
        #expect(saved.first?["frame"] as? Int == 1_183_248)
        #expect(saved.first?["confirmedFrame"] as? Int == 1_080_000)
    }

    @Test("A Take whose Drive was never lost doesn't mention it")
    func leftOutWhenNil() throws {
        try Self.metadata().write(to: folder)

        #expect(try savedJSON()["driveLost"] == nil)
        #expect(try TakeMetadata.read(fromTakeFolder: folder).driveLost == nil)
    }

    @Test("A Take.json from before driveLost opens, with none, and keeps the rest")
    func oldJSONDecodes() throws {
        try Data(Self.oldJSON.utf8).write(to: folder.appending(path: TakeMetadata.fileName))

        let take = try TakeMetadata.read(fromTakeFolder: folder)
        #expect(take.driveLost == nil)
        #expect(take.gaps == [TakeMetadata.Gap(copy: .drive, start: 100, end: 200)])
        #expect(take.abandonedCopies == [.drive])
        #expect(take.unknownFields == nil, "nothing in it is unknown")
    }

    @Test("driveLost is a known field: saved again beside a newer version's field, which is kept")
    func unknownFieldsKept() throws {
        let json = Self.oldJSON.replacingOccurrences(
            of: "\"abandonedCopies\"",
            with: """
            "driveLost": [{"at": "2026-12-24T20:14:03Z", "frame": 1183248, "confirmedFrame": 1080000}],
            "futureLog": [{"position": 500, "what": "something new"}], "abandonedCopies"
            """)
        try Data(json.utf8).write(to: folder.appending(path: TakeMetadata.fileName))

        var take = try TakeMetadata.read(fromTakeFolder: folder)
        #expect(take.driveLost == [Self.losses[0]])
        let unknown = try #require(take.unknownFields).merged(into: Data("{}".utf8))
        #expect(try #require(JSONSerialization.jsonObject(with: unknown) as? [String: Any]).keys.sorted() == ["futureLog"])

        take.driveLost?.append(Self.losses[1])
        try take.write(to: folder)
        let saved = try savedJSON()
        #expect((saved["driveLost"] as? [[String: Any]])?.count == 2)
        #expect(saved["futureLog"] != nil, "the newer version's field is kept")
        #expect(try TakeMetadata.read(fromTakeFolder: folder).driveLost == Self.losses)
    }
}
