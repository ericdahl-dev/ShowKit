import Destinations
import Foundation
import TakeFile

/// One Take opened to play it back (#1282, for Virtual Soundcheck #531): the Copy to play and which USB Channels each Stem
/// holds, so each Stem can go back to the USB return of the channel it was recorded from.
public struct TakeContents: Equatable, Sendable {
    /// One Stem file and the USB Channels it holds, from 1: one for a mono Stem, two (left, then right) for a stereo pair.
    public struct Stem: Equatable, Sendable {
        public var file: URL
        public var name: String
        public var usbChannels: [Int]

        public init(file: URL, name: String, usbChannels: [Int]) {
            self.file = file
            self.name = name
            self.usbChannels = usbChannels
        }
    }

    public var metadata: TakeMetadata
    /// The Take folder in the Copy being played.
    public var folder: URL
    public var copy: DestinationKind
    /// How that Copy stands: complete, Repaired, or with Gaps that play as silence.
    public var outcome: CopyOutcome
    /// The Stems whose files are in `folder`, in USB Channel order. A Stem whose file is missing is left out, so its
    /// channels play silence.
    public var stems: [Stem]

    public init(metadata: TakeMetadata, folder: URL, copy: DestinationKind, outcome: CopyOutcome) {
        self.metadata = metadata
        self.folder = folder
        self.copy = copy
        self.outcome = outcome
        stems = metadata.usbChannels
            .map { Stem(file: folder.appending(path: $0.stemFile), name: $0.name,
                        usbChannels: Array($0.usbChannel ..< $0.usbChannel + $0.channelCount)) }
            .filter { FileManager.default.fileExists(atPath: $0.file.path) }
            .sorted { ($0.usbChannels.first ?? 0) < ($1.usbChannels.first ?? 0) }
    }

    public var sampleRate: Int { metadata.sampleRate }
    /// The operator's Markers, in the order they were placed, to jump between.
    public var markers: [TakeMetadata.Marker] { metadata.operatorMarkers }

    /// The Stem that holds `usbChannel`, or nil when the Take has none for it.
    public func stem(forUSBChannel usbChannel: Int) -> Stem? {
        stems.first { $0.usbChannels.contains(usbChannel) }
    }

    /// The USB Channels from 1 up to the highest one with a Stem that have none, such as a channel not armed for this
    /// Take. Their returns get silence.
    public var silentUSBChannels: [Int] {
        let held = Set(stems.flatMap(\.usbChannels))
        guard let highest = held.max() else { return [] }
        return (1...highest).filter { !held.contains($0) }
    }
}

extension ShowList {
    /// Each Take of a Show, opened from the Copy best to play: a complete or Repaired one over one with Gaps, and the
    /// Device's when both stand the same. A Device Take that holds only stand-ins (Drive only, ADR 0006) isn't a whole
    /// Copy, so its Drive Copy is played. In Take order.
    public static func takes(deviceShow: URL, driveShow: URL?) -> [TakeContents] {
        let order: [CopyOutcome] = [.complete, .repaired, .hasGaps, .repairFailed]
        func rank(_ outcome: CopyOutcome) -> Int { order.firstIndex(of: outcome) ?? order.count }
        var copies: [(kind: DestinationKind, show: URL)] = [(.device, deviceShow)]
        if let driveShow { copies.append((.drive, driveShow)) }
        var best: [Int: TakeContents] = [:]
        for (kind, show) in copies {
            let found: [(folder: URL, take: TakeMetadata)] = takeMetadata(in: show)
            for (folder, take) in found where !(kind == .device && take.standIns != nil) {
                let contents = TakeContents(metadata: take, folder: folder, copy: kind, outcome: take.outcome(ofCopy: kind))
                if let held = best[take.take], rank(held.outcome) <= rank(contents.outcome) { continue }
                best[take.take] = contents
            }
        }
        return best.values.sorted { $0.metadata.take < $1.metadata.take }
    }
}
