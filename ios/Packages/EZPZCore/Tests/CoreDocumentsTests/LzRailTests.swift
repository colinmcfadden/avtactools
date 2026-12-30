import Testing

@testable import CoreDocuments

@Suite struct LzRailTests {
    @Test func countsTheButtonsThatStandInTheRoom() {
        #expect(LzRail.fits(room: 48, size: 48, gap: 8) == 1)
        #expect(LzRail.fits(room: 103, size: 48, gap: 8) == 1)
        #expect(LzRail.fits(room: 104, size: 48, gap: 8) == 2)
        #expect(LzRail.fits(room: 40, size: 48, gap: 8) == 0)
        #expect(LzRail.fits(room: -10, size: 48, gap: 8) == 0)
        #expect(LzRail.fits(room: .infinity, size: 48, gap: 8) == 0)
    }

    @Test func showsEveryToolWhereTheyAllFit() {
        #expect(LzRail.split(count: 8, fits: 8, on: nil) == (Array(0..<8), []))
        #expect(LzRail.split(count: 8, fits: 12, on: 3) == (Array(0..<8), []))
    }

    @Test func foldsTheRestIntoMoreAndKeepsTheToolThatIsOnInSight() {
        #expect(LzRail.split(count: 8, fits: 4, on: nil) == ([0, 1, 2], [3, 4, 5, 6, 7]))
        #expect(LzRail.split(count: 8, fits: 4, on: 1) == ([0, 1, 2], [3, 4, 5, 6, 7]))
        #expect(LzRail.split(count: 8, fits: 4, on: 6) == ([0, 1, 6], [2, 3, 4, 5, 7]))
        // Only More fits: the tool that is on is ticked in its list.
        #expect(LzRail.split(count: 8, fits: 1, on: 6) == ([], Array(0..<8)))
        #expect(LzRail.split(count: 8, fits: 0, on: 6) == ([], []))
    }
}
