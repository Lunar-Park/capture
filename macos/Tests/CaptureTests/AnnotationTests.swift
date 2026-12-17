import CoreGraphics
import XCTest

@testable import capture

/// Reads one pixel (top-left origin) from any image as RGBA bytes.
func pixel(_ image: CGImage, x: Int, y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
    let width = image.width
    let height = image.height
    var data = [UInt8](repeating: 0, count: width * height * 4)
    let context = CGContext(
        data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    let i = (y * width + x) * 4
    return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]), Int(data[i + 3]))
}

func solidImage(width: Int, height: Int, white: Bool = true) -> CGImage {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue)!
    context.setFillColor(white ? CGColor(gray: 1, alpha: 1) : CGColor(gray: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()!
}

final class AnnotationStoreTests: XCTestCase {
    func testPenKeepsPointsPastTheMinimumStep() {
        var store = AnnotationStore()
        store.begin(tool: .pen, color: .red, at: CGPoint(x: 0, y: 0))
        store.extend(to: CGPoint(x: 0.5, y: 0))  // too small to matter
        store.extend(to: CGPoint(x: 5, y: 0))
        store.extend(to: CGPoint(x: 10, y: 4))
        store.end()
        XCTAssertEqual(store.strokes.count, 1)
        XCTAssertEqual(store.strokes[0].points.count, 3)
        XCTAssertNil(store.current)
    }

    func testShapesKeepOnlyTheirTwoCorners() {
        var store = AnnotationStore()
        store.begin(tool: .box, color: .blue, at: CGPoint(x: 10, y: 10))
        for x in stride(from: 20, through: 80, by: 10) { store.extend(to: CGPoint(x: CGFloat(x), y: 40)) }
        store.end()
        XCTAssertEqual(store.strokes[0].points, [CGPoint(x: 10, y: 10), CGPoint(x: 80, y: 40)])
    }

    func testUndoDropsTheNewestAndClearDropsAll() {
        var store = AnnotationStore()
        for i in 0..<3 {
            store.begin(tool: .arrow, color: .red, at: CGPoint(x: CGFloat(i), y: 0))
            store.extend(to: CGPoint(x: CGFloat(i) + 20, y: 0))
            store.end()
        }
        store.undo()
        XCTAssertEqual(store.strokes.count, 2)
        store.clear()
        XCTAssertTrue(store.isEmpty)
    }

    func testUndoDuringADragDropsOnlyTheStrokeInProgress() {
        var store = AnnotationStore()
        store.begin(tool: .pen, color: .red, at: .zero)
        store.extend(to: CGPoint(x: 10, y: 10))
        store.end()
        store.begin(tool: .pen, color: .red, at: CGPoint(x: 50, y: 50))
        store.undo()
        XCTAssertEqual(store.strokes.count, 1)
        XCTAssertNil(store.current)
    }

    func testAllIncludesTheStrokeBeingDrawn() {
        var store = AnnotationStore()
        store.begin(tool: .highlighter, color: .yellow, at: .zero)
        XCTAssertEqual(store.all.count, 1)
        XCTAssertTrue(store.strokes.isEmpty)
        XCTAssertFalse(store.isEmpty)
    }

    func testStartingANewStrokeFinishesTheLastOne() {
        var store = AnnotationStore()
        store.begin(tool: .pen, color: .red, at: .zero)
        store.begin(tool: .pen, color: .red, at: CGPoint(x: 5, y: 5))
        XCTAssertEqual(store.strokes.count, 1)
        XCTAssertNotNil(store.current)
    }

    func testExtendWithoutAStrokeIsHarmless() {
        var store = AnnotationStore()
        store.extend(to: CGPoint(x: 3, y: 3))
        store.end()
        XCTAssertTrue(store.isEmpty)
    }
}

final class StrokePainterTests: XCTestCase {
    func testArrowHasHeadBarbsBeyondItsShaft() {
        let stroke = Stroke(
            tool: .arrow, color: .red, points: [CGPoint(x: 0, y: 50), CGPoint(x: 100, y: 50)])
        let box = StrokePainter.path(for: stroke).boundingBox
        XCTAssertEqual(box.minX, 0, accuracy: 0.01)
        XCTAssertEqual(box.maxX, 100, accuracy: 0.01)
        XCTAssertGreaterThan(box.height, 4)  // barbs fan out either side of the shaft
    }

    func testTinyArrowIsJustALine() {
        let stroke = Stroke(
            tool: .arrow, color: .red, points: [CGPoint(x: 0, y: 0), CGPoint(x: 4, y: 0)])
        XCTAssertEqual(StrokePainter.path(for: stroke).boundingBox.height, 0, accuracy: 0.001)
    }

    func testBoxCoversItsCornersInAnyDragDirection() {
        let stroke = Stroke(
            tool: .box, color: .green, points: [CGPoint(x: 80, y: 60), CGPoint(x: 20, y: 10)])
        let box = StrokePainter.path(for: stroke).boundingBox
        XCTAssertEqual(box, CGRect(x: 20, y: 10, width: 60, height: 50))
    }

    func testASingleClickDrawsADot() {
        let stroke = Stroke(tool: .pen, color: .red, points: [CGPoint(x: 9, y: 9)])
        XCTAssertFalse(StrokePainter.path(for: stroke).isEmpty)
    }

    func testHighlighterIsTranslucentAndWide() {
        XCTAssertLessThan(Stroke(tool: .highlighter, color: .yellow, points: []).alpha, 1)
        XCTAssertGreaterThan(AnnotationTool.highlighter.width, AnnotationTool.pen.width * 3)
        XCTAssertEqual(Stroke(tool: .pen, color: .red, points: []).alpha, 1)
    }
}

final class AnnotationRendererTests: XCTestCase {
    func testMarksLandWhereTheyWereDrawnOnARetinaFrame() throws {
        // A 20×10 pt region captured at 2×: 40×20 px.
        let base = solidImage(width: 40, height: 20)
        let stroke = Stroke(
            tool: .pen, color: .red, points: [CGPoint(x: 2, y: 5), CGPoint(x: 18, y: 5)])
        let marked = try XCTUnwrap(
            AnnotationRenderer.render([stroke], onto: base, regionSize: CGSize(width: 20, height: 10)))
        XCTAssertEqual(marked.width, 40)
        XCTAssertEqual(marked.height, 20)

        let onStroke = pixel(marked, x: 20, y: 10)  // (10 pt, 5 pt)
        XCTAssertGreaterThan(onStroke.r, 200)
        XCTAssertLessThan(onStroke.g, 120)
        XCTAssertLessThan(onStroke.b, 120)

        let above = pixel(marked, x: 20, y: 2)  // (10 pt, 1 pt): well clear of the stroke
        XCTAssertEqual([above.r, above.g, above.b], [255, 255, 255])
    }

    func testTopOfTheRegionIsTheTopOfTheImage() throws {
        // Strokes are y-down; a mark near y = 1 must land in the top rows.
        let base = solidImage(width: 20, height: 20)
        let stroke = Stroke(
            tool: .pen, color: .blue, points: [CGPoint(x: 2, y: 2), CGPoint(x: 18, y: 2)])
        let marked = try XCTUnwrap(
            AnnotationRenderer.render([stroke], onto: base, regionSize: CGSize(width: 20, height: 20)))
        XCTAssertLessThan(pixel(marked, x: 10, y: 2).r, 120)  // blue ink: red channel low
        XCTAssertEqual(pixel(marked, x: 10, y: 17).r, 255)  // bottom still white
    }

    func testHighlighterLeavesTextReadable() throws {
        let base = solidImage(width: 40, height: 40, white: false)  // black "text"
        let stroke = Stroke(
            tool: .highlighter, color: .yellow, points: [CGPoint(x: 2, y: 20), CGPoint(x: 38, y: 20)])
        let marked = try XCTUnwrap(
            AnnotationRenderer.render([stroke], onto: base, regionSize: CGSize(width: 40, height: 40)))
        let p = pixel(marked, x: 20, y: 20)
        // About 40 % yellow over black: tinted, but far from solid yellow.
        XCTAssertGreaterThan(p.r, 60)
        XCTAssertLessThan(p.r, 140)
    }

    func testNothingToDrawGivesNoImage() {
        XCTAssertNil(
            AnnotationRenderer.render(
                [], onto: solidImage(width: 4, height: 4), regionSize: CGSize(width: 4, height: 4)))
        let stroke = Stroke(tool: .pen, color: .red, points: [.zero])
        XCTAssertNil(
            AnnotationRenderer.render(
                [stroke], onto: solidImage(width: 4, height: 4), regionSize: .zero))
    }

    func testOriginalFrameIsUntouched() throws {
        let base = solidImage(width: 20, height: 20)
        let stroke = Stroke(
            tool: .pen, color: .red, points: [CGPoint(x: 2, y: 10), CGPoint(x: 18, y: 10)])
        _ = AnnotationRenderer.render([stroke], onto: base, regionSize: CGSize(width: 20, height: 20))
        let p = pixel(base, x: 10, y: 10)
        XCTAssertEqual([p.r, p.g, p.b], [255, 255, 255])
    }
}

final class ToolbarGeometryTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private let size = CGSize(width: 356, height: 40)

    func testSitsBelowTheIndicatorWhenThereIsRoom() {
        let hud = CGRect(x: 500, y: 300, width: 348, height: 44)
        let frame = RegionGeometry.toolbarFrame(attachedTo: hud, size: size, in: screen)
        XCTAssertEqual(frame.maxY, hud.minY - 6, accuracy: 0.01)
        XCTAssertEqual(frame.midX, hud.midX, accuracy: 0.01)
    }

    func testMovesAboveTheIndicatorAtTheBottomEdge() {
        let hud = CGRect(x: 500, y: 6, width: 348, height: 44)
        let frame = RegionGeometry.toolbarFrame(attachedTo: hud, size: size, in: screen)
        XCTAssertEqual(frame.minY, hud.maxY + 6, accuracy: 0.01)
    }

    func testStaysOnScreenHorizontally() {
        let hud = CGRect(x: 1300, y: 300, width: 348, height: 44)
        let frame = RegionGeometry.toolbarFrame(attachedTo: hud, size: size, in: screen)
        XCTAssertLessThanOrEqual(frame.maxX, screen.maxX - 6 + 0.01)
        let left = RegionGeometry.toolbarFrame(
            attachedTo: CGRect(x: -100, y: 300, width: 348, height: 44), size: size, in: screen)
        XCTAssertGreaterThanOrEqual(left.minX, screen.minX + 6 - 0.01)
    }
}

@MainActor
final class AnnotationControllerTests: XCTestCase {
    func testDrawingThenCapturingTakesTheMarksAndClearsThem() {
        let controller = AnnotationController()
        var changes = 0
        controller.onChange = { changes += 1 }

        controller.select(tool: .box)
        controller.select(color: .green)
        controller.pointerDown(at: CGPoint(x: 10, y: 10))
        controller.pointerMoved(to: CGPoint(x: 60, y: 40))
        controller.pointerUp()

        let shot = controller.snapshot()
        XCTAssertEqual(shot.count, 1)
        XCTAssertEqual(shot[0].tool, .box)
        XCTAssertEqual(shot[0].color, .green)
        XCTAssertTrue(controller.hasMarks)

        controller.clearAfterCapture()
        XCTAssertFalse(controller.hasMarks)
        XCTAssertTrue(controller.snapshot().isEmpty)
        XCTAssertGreaterThanOrEqual(changes, 2)  // marks appeared, then vanished
    }

    func testAStrokeInProgressIsPartOfTheSnapshot() {
        let controller = AnnotationController()
        controller.pointerDown(at: CGPoint(x: 1, y: 1))
        controller.pointerMoved(to: CGPoint(x: 30, y: 30))
        XCTAssertEqual(controller.snapshot().count, 1)
        // The capture clears it; the rest of the drag is dropped, not drawn.
        controller.clearAfterCapture()
        controller.pointerMoved(to: CGPoint(x: 60, y: 60))
        controller.pointerUp()
        XCTAssertFalse(controller.hasMarks)
    }

    func testUndoRemovesOneMarkAtATime() {
        let controller = AnnotationController()
        for x in [10, 40] {
            controller.pointerDown(at: CGPoint(x: x, y: 5))
            controller.pointerMoved(to: CGPoint(x: x + 20, y: 5))
            controller.pointerUp()
        }
        controller.undo()
        XCTAssertEqual(controller.snapshot().count, 1)
        controller.undo()
        XCTAssertFalse(controller.hasMarks)
    }

    func testModeCannotStartWithoutARegion() {
        let controller = AnnotationController()
        controller.setActive(true)  // no windows attached
        XCTAssertFalse(controller.isActive)
    }
}
