import XCTest

@testable import capture

final class RegionTests: XCTestCase {
    func testRectNormalizesAnyDragDirection() {
        let r = RegionGeometry.rect(from: CGPoint(x: 50, y: 80), to: CGPoint(x: 10, y: 20))
        XCTAssertEqual(r, CGRect(x: 10, y: 20, width: 40, height: 60))
    }

    func testLocalToDisplayFlipsYAxis() {
        // Bottom-left 100x50 box on a 1000-tall screen sits at y=950 top-left.
        let local = CGRect(x: 0, y: 0, width: 100, height: 50)
        let d = RegionGeometry.displayRect(fromLocal: local, screenHeight: 1000)
        XCTAssertEqual(d, CGRect(x: 0, y: 950, width: 100, height: 50))
    }

    func testDisplayRectSnapsToWholePoints() {
        let local = CGRect(x: 10.4, y: 20.6, width: 30.2, height: 10.2)
        let d = RegionGeometry.displayRect(fromLocal: local, screenHeight: 100)
        XCTAssertEqual(d.minX, d.minX.rounded())
        XCTAssertEqual(d.minY, d.minY.rounded())
        XCTAssertEqual(d.width, d.width.rounded())
        XCTAssertEqual(d.height, d.height.rounded())
        XCTAssertTrue(d.contains(CGRect(x: 10.4, y: 69.2, width: 30.2, height: 10.2)))
    }

    func testDisplayToScreenRoundTripsOnSecondaryDisplay() {
        // A display left of and below the main one: negative global origin.
        let frame = CGRect(x: -1920, y: -200, width: 1920, height: 1080)
        let local = CGRect(x: 100, y: 300, width: 400, height: 250)
        let display = RegionGeometry.displayRect(fromLocal: local, screenHeight: frame.height)
        let global = RegionGeometry.screenRect(fromDisplay: display, screenFrame: frame)
        XCTAssertEqual(global.minX, frame.minX + local.minX)
        XCTAssertEqual(global.minY, frame.minY + local.minY)
        XCTAssertEqual(global.size, local.size)
    }

    func testClampAndUsable() {
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
        XCTAssertEqual(
            RegionGeometry.clamp(CGRect(x: 90, y: 90, width: 50, height: 50), to: bounds),
            CGRect(x: 90, y: 90, width: 10, height: 10))
        XCTAssertFalse(RegionGeometry.isUsable(CGRect(x: 0, y: 0, width: 4, height: 400)))
        XCTAssertTrue(RegionGeometry.isUsable(CGRect(x: 0, y: 0, width: 16, height: 16)))
    }
}

final class HUDPlacementTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    private let size = CGSize(width: 250, height: 34)

    func testCentersBelowRegion() {
        let region = CGRect(x: 400, y: 300, width: 800, height: 400)
        let f = RegionGeometry.hudFrame(below: region, size: size, in: screen)
        XCTAssertEqual(f.midX, region.midX)
        XCTAssertEqual(f.maxY, region.minY - 16)
    }

    func testNarrowRegionAtLeftEdgeStaysOnScreen() {
        let region = CGRect(x: 0, y: 300, width: 100, height: 400)
        let f = RegionGeometry.hudFrame(below: region, size: size, in: screen)
        XCTAssertGreaterThanOrEqual(f.minX, 6)
    }

    func testStaysAtBottomWhenRegionTouchesBottom() {
        let region = CGRect(x: 400, y: 0, width: 800, height: 400)
        let f = RegionGeometry.hudFrame(below: region, size: size, in: screen)
        XCTAssertEqual(f.minY, screen.minY + 6)
        XCTAssertLessThan(f.maxY, region.maxY)
    }

    func testFallsInsideWhenFullScreen() {
        let f = RegionGeometry.hudFrame(below: screen, size: size, in: screen)
        XCTAssertEqual(f.minY, screen.minY + 6)
    }
}

final class HUDDisplayEdgeTests: XCTestCase {
    func testSecondaryDisplayWithNegativeOrigin() {
        let screen = CGRect(x: -1920, y: -1080, width: 1920, height: 1080)
        let region = CGRect(x: -1500, y: -900, width: 600, height: 500)
        let frame = RegionGeometry.hudFrame(below: region, size: CGSize(width: 304, height: 44), in: screen)
        XCTAssertEqual(frame.midX, region.midX)
        XCTAssertEqual(frame.maxY, region.minY - 16)
        XCTAssertTrue(screen.contains(frame))
    }

    func testDockInsetKeepsIndicatorVisibleWithoutJumpingAbove() {
        let visible = CGRect(x: 0, y: 80, width: 1920, height: 970)
        let region = CGRect(x: 400, y: 100, width: 800, height: 700)
        let frame = RegionGeometry.hudFrame(below: region, size: CGSize(width: 304, height: 44), in: visible)
        XCTAssertEqual(frame.minY, visible.minY + 6)
        XCTAssertTrue(visible.contains(frame))
    }

    func testRightEdgeAndOversizedIndicatorStayWithinDisplay() {
        let screen = CGRect(x: 0, y: 0, width: 200, height: 100)
        let frame = RegionGeometry.hudFrame(
            below: CGRect(x: 180, y: 80, width: 20, height: 20),
            size: CGSize(width: 304, height: 44), in: screen)
        XCTAssertTrue(screen.contains(frame))
        XCTAssertEqual(frame.maxX, screen.maxX - 6)
    }
}
