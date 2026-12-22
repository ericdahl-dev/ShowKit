@testable import Destinations
import Foundation
import Testing

// `DriveFolderStore` is Apple-only (#13). `availableBytes(at:)` reads a volume's two free-space figures and hands both
// to `usableBytes` (#64). These tests fail if a later edit drops either figure on the way (#66).
#if canImport(Darwin)
@Suite("Available bytes")
struct AvailableBytesTests {
    let folder = FileManager.default.temporaryDirectory

    @Test("The important figure reaches usableBytes: it wins when it is the smaller one")
    func importantFigureIsPassed() {
        let bytes = DriveFolderStore.availableBytes(at: folder) { _ in (important: 1_500_000_000, plain: 4_000_000_000) }
        #expect(bytes == 1_500_000_000)
    }

    @Test("The plain figure reaches usableBytes: it wins when it is the smaller one")
    func plainFigureIsPassed() {
        let bytes = DriveFolderStore.availableBytes(at: folder) { _ in (important: 9_000_000_000, plain: 2_000_000_000) }
        #expect(bytes == 2_000_000_000)
    }

    @Test("The figures are read for the URL asked about")
    func figuresAreReadForTheURL() {
        var asked: [URL] = []
        _ = DriveFolderStore.availableBytes(at: folder) { url in
            asked.append(url)
            return (important: nil, plain: nil)
        }
        #expect(asked == [folder])
    }

    @Test("A real volume gives both figures")
    func realVolumeGivesBothFigures() {
        // The home directory's volume, not the temp directory's: a temp directory can sit on a RAM disk or a
        // network volume that reports no important figure (#70). The home volume is APFS and reports both.
        let figures = DriveFolderStore.volumeFigures(at: FileManager.default.homeDirectoryForCurrentUser)
        #expect(figures.important != nil, "the important-usage figure was not read")
        #expect(figures.plain != nil, "the plain figure was not read")
    }
}
#endif
