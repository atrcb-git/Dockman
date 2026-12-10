import XCTest
import ConfigKit
@testable import DockKit

final class SpreadLayoutTests: XCTestCase {
    private let icon: CGFloat = 52
    private let gap: CGFloat = 8

    /// Leading-edge position of each view after spreading, with the row shifted
    /// by −extraBefore (what DockContentView applies).
    private func positions(_ rest: [CGFloat], _ l: Magnifier.Layout) -> [(start: CGFloat, len: CGFloat)] {
        var x = -l.extraBefore
        return zip(rest, l.scales).map { len, s in
            defer { x += len + icon * (s - 1) + gap }
            return (x, len + icon * (s - 1))
        }
    }

    func testRestLevelChangesNothing() {
        let rest = Array(repeating: icon, count: 5)
        let l = Magnifier.layout(restLengths: rest, magnifiable: Array(repeating: true, count: 5),
                                 spacing: gap, iconSize: icon, cursor: 100, level: 0)
        XCTAssertEqual(l.scales, Array(repeating: 1, count: 5))
        XCTAssertEqual(l.totalExtra, 0)
        XCTAssertEqual(l.extraBefore, 0)
    }

    func testIconUnderCursorStaysUnderCursor() {
        let rest = Array(repeating: icon, count: 7)
        let cursor: CGFloat = 3 * (icon + gap) + 20          // inside the 4th icon
        let l = Magnifier.layout(restLengths: rest, magnifiable: Array(repeating: true, count: 7),
                                 spacing: gap, iconSize: icon, cursor: cursor, level: 1)
        let p = positions(rest, l)[3]
        XCTAssertTrue(cursor >= p.start && cursor <= p.start + p.len, "cursor must still be over icon 3")
        // Same fractional spot within the icon as at rest.
        XCTAssertEqual((cursor - p.start) / p.len, 20 / icon, accuracy: 0.001)
    }

    func testNeighboursPushApartAndPeakIsUnderCursor() {
        let rest = Array(repeating: icon, count: 7)
        let center = 3 * (icon + gap) + icon / 2
        let l = Magnifier.layout(restLengths: rest, magnifiable: Array(repeating: true, count: 7),
                                 spacing: gap, iconSize: icon, cursor: center, level: 1)
        XCTAssertEqual(l.scales[3], Magnifier.maxScale, accuracy: 0.0001)
        XCTAssertEqual(l.extraBefore, l.totalExtra / 2, accuracy: 0.0001, "centered cursor spreads evenly")
        let p = positions(rest, l)
        for i in 1..<p.count {   // no overlaps
            XCTAssertGreaterThanOrEqual(p[i].start, p[i - 1].start + p[i - 1].len + gap - 0.0001)
        }
    }

    func testSeparatorsDoNotGrow() {
        let rest: [CGFloat] = [icon, 14, icon]
        let l = Magnifier.layout(restLengths: rest, magnifiable: [true, false, true],
                                 spacing: gap, iconSize: icon, cursor: icon + gap + 7, level: 1)
        XCTAssertEqual(l.scales[1], 1)
    }

    func testShiftIsContinuousAcrossIconBoundary() {
        let rest = Array(repeating: icon, count: 5)
        let flags = Array(repeating: true, count: 5)
        let a = Magnifier.layout(restLengths: rest, magnifiable: flags, spacing: gap,
                                 iconSize: icon, cursor: icon - 0.01, level: 1)
        let b = Magnifier.layout(restLengths: rest, magnifiable: flags, spacing: gap,
                                 iconSize: icon, cursor: icon + 0.01, level: 1)
        XCTAssertEqual(a.extraBefore, b.extraBefore, accuracy: 0.1)
    }

    func testSpreadNeverExceedsReserve() {
        let rest = Array(repeating: icon, count: 12)
        let flags = Array(repeating: true, count: 12)
        let reserve = Magnifier.spreadReserve(iconSize: icon, enabled: true)
        var c: CGFloat = -40
        while c < 12 * (icon + gap) + 40 {
            let l = Magnifier.layout(restLengths: rest, magnifiable: flags, spacing: gap,
                                     iconSize: icon, cursor: c, level: 1)
            XCTAssertLessThanOrEqual(l.extraBefore, reserve)
            XCTAssertLessThanOrEqual(l.totalExtra - l.extraBefore, reserve)
            c += 3
        }
    }

    func testHiddenOffsetPointsAtTheEdge() {
        let size = NSSize(width: 400, height: 90)
        XCTAssertEqual(DockController.hiddenOffset(edge: .bottom, size: size), CGVector(dx: 0, dy: -90))
        XCTAssertEqual(DockController.hiddenOffset(edge: .top, size: size), CGVector(dx: 0, dy: 90))
        XCTAssertEqual(DockController.hiddenOffset(edge: .left, size: size), CGVector(dx: -400, dy: 0))
        XCTAssertEqual(DockController.hiddenOffset(edge: .right, size: size), CGVector(dx: 400, dy: 0))
    }
}
