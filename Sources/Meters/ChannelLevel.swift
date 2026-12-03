/// One channel's levels over the time since the last read.
public struct ChannelLevel: Equatable, Sendable {
    /// Largest magnitude, 0...1 of full scale.
    public var peak: Float
    /// Average of the magnitudes, 0...1 of full scale; 0 when there were no frames.
    public var meanRectified: Float
    public var frames: Int

    public init(peak: Float, meanRectified: Float, frames: Int) {
        self.peak = peak
        self.meanRectified = meanRectified
        self.frames = frames
    }
}
