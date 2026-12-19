import BroadcastWave
import Foundation

extension TakeContents {
    /// The Take's length in frames: its longest Stem, as each Stem file's header declares it (capped at the file, as
    /// `StemFile.frameCount`). A Stem that is missing or can't be read counts as empty, so a Take with no readable Stem
    /// is 0 frames long. A stereo Stem counts frames, not samples.
    ///
    /// Reads each Stem's header from disk, so call it once when opening a Take, not on every position update (#56).
    public func lengthFrames() -> Int {
        Int(clamping: stems.compactMap { try? StemFile.inspect($0.file).frameCount }.max() ?? 0)
    }
}

extension PositionRules {
    /// The rules for a ShowRecorder Take: its rate and its operator's Markers, as long as its longest Stem
    /// (`TakeContents.lengthFrames()`, which reads each Stem's header).
    public init(take: TakeContents) {
        self.init(take: take, lengthFrames: take.lengthFrames())
    }
}
