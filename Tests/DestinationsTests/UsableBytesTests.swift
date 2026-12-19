@testable import Destinations
import Testing

// Pure arithmetic, so these run on Linux too. The "important usage" figure counts purgeable space the system may not
// free in time, so a low-space check that trusts it can pass and the write then fails (NSCocoaErrorDomain 640,
// ShowRecorder #992). The smaller figure is the one a Take can count on.
@Suite("Usable bytes")
struct UsableBytesTests {
    @Test("When the important figure is above the plain one, the plain one is used")
    func importantAbovePlain() {
        #expect(usableBytes(important: 9_000_000_000, plain: 2_000_000_000) == 2_000_000_000)
    }

    @Test("When the important figure is below the plain one, the important one is used")
    func importantBelowPlain() {
        #expect(usableBytes(important: 1_500_000_000, plain: 4_000_000_000) == 1_500_000_000)
    }

    @Test("A volume that reports no important figure falls back to the plain one")
    func importantMissing() {
        #expect(usableBytes(important: nil, plain: 3_000_000_000) == 3_000_000_000)
    }

    @Test("A volume that reports an important figure of 0 (an external Drive) falls back to the plain one")
    func importantZero() {
        #expect(usableBytes(important: 0, plain: 3_000_000_000) == 3_000_000_000)
    }

    @Test("A volume that reports no plain figure keeps the important one")
    func plainMissing() {
        #expect(usableBytes(important: 5_000_000_000, plain: nil) == 5_000_000_000)
    }

    @Test("A volume that reports neither figure has none")
    func bothMissing() {
        #expect(usableBytes(important: nil, plain: nil) == 0)
        #expect(usableBytes(important: 0, plain: nil) == 0)
    }

    @Test("A negative plain figure gives none, never a negative size")
    func plainNegative() {
        #expect(usableBytes(important: 5_000_000_000, plain: -1) == 0)
        #expect(usableBytes(important: nil, plain: -4_096) == 0)
    }

    @Test("Sizes above 4 GB survive")
    func largeSizes() {
        #expect(usableBytes(important: 600_000_000_000, plain: 500_000_000_000) == 500_000_000_000)
    }
}
