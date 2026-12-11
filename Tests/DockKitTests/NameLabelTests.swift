import XCTest
import ConfigKit
@testable import DockKit

final class NameLabelTests: XCTestCase {
    private let screen = NSRect(x: 0, y: 0, width: 1000, height: 800)
    private let size = NSSize(width: 80, height: 24)

    func testBottomDockLabelSitsAboveIconCentered() {
        let icon = NSRect(x: 400, y: 20, width: 52, height: 52)
        let f = DockNameLabel.frame(size: size, beside: icon, edge: .bottom, screenFrame: screen)
        XCTAssertEqual(f.minY, icon.maxY + DockNameLabel.gap)
        XCTAssertEqual(f.midX, icon.midX)
    }

    func testLeftDockLabelSitsRightOfIcon() {
        let icon = NSRect(x: 10, y: 400, width: 52, height: 52)
        let f = DockNameLabel.frame(size: size, beside: icon, edge: .left, screenFrame: screen)
        XCTAssertEqual(f.minX, icon.maxX + DockNameLabel.gap)
        XCTAssertEqual(f.midY, icon.midY)
    }

    func testRightAndTopGoInward() {
        let icon = NSRect(x: 900, y: 700, width: 52, height: 52)
        XCTAssertEqual(DockNameLabel.frame(size: size, beside: icon, edge: .right, screenFrame: screen).maxX,
                       icon.minX - DockNameLabel.gap)
        XCTAssertEqual(DockNameLabel.frame(size: size, beside: icon, edge: .top, screenFrame: screen).maxY,
                       icon.minY - DockNameLabel.gap)
    }

    func testClampedInsideScreenAtCorners() {
        let icon = NSRect(x: 0, y: 20, width: 30, height: 30)   // icon at the far left
        let f = DockNameLabel.frame(size: size, beside: icon, edge: .bottom, screenFrame: screen)
        XCTAssertGreaterThanOrEqual(f.minX, screen.minX)
    }
}
