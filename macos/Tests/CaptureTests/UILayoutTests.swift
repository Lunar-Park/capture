import AppKit
import XCTest

@testable import capture

/// Lays the real indicator and tool bar out offscreen and checks nothing is
/// clipped, overlapped or squeezed to nothing, in every state the indicator
/// can be in. (A layout mistake otherwise only shows up as a log line and a
/// button in the wrong place.)
@MainActor
final class UILayoutTests: XCTestCase {
    private func host(_ view: NSView) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: view.frame.size), styleMask: .borderless,
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        return window
    }

    private func descendants<T: NSView>(of view: NSView, as type: T.Type) -> [T] {
        view.subviews.flatMap { sub in
            (sub as? T).map { [$0] } ?? [] + descendants(of: sub, as: type)
        }
    }

    private func frame(of view: NSView, in root: NSView) -> CGRect {
        root.convert(view.bounds, from: view)
    }

    func testIndicatorFitsEveryState() {
        let states: [(status: String?, live: HUDView.LiveState, annotating: Bool)] = [
            (nil, .off, false),
            ("Preparing screenshots…", .off, false),
            ("Loading voice…", .preparing, false),
            ("Voice unavailable", .on, true),
            ("Screenshots unavailable", .unavailable, false),
            (nil, .on, true),
        ]
        for state in states {
            let view = HUDView(frame: NSRect(origin: .zero, size: RecordingHUD.size))
            view.setStatus(state.status)
            view.setLive(state.live)
            view.setAnnotating(state.annotating, hasMarks: state.annotating)
            view.setElapsed(36_000 + 59 * 60 + 59)  // the widest timer, 10:59:59
            view.setShots(1234)
            let window = host(view)
            defer { window.close() }

            let buttons = descendants(of: view, as: CaptureIconButton.self)
            XCTAssertEqual(buttons.count, 2, "\(state)")
            let frames = buttons.map { frame(of: $0, in: view) }
            for (button, rect) in zip(buttons, frames) {
                XCTAssertTrue(view.bounds.contains(rect), "\(button.toolTip ?? "?") is clipped in \(state)")
                XCTAssertEqual(rect.width, 26, accuracy: 0.5)
            }
            XCTAssertFalse(frames[0].intersects(frames[1]), "buttons overlap in \(state)")
            // The slot between the timer and the buttons keeps a usable width.
            let slotRight = frames.map(\.minX).min() ?? 0
            XCTAssertGreaterThan(slotRight, 150, "controls crowd the timer in \(state)")
        }
    }

    func testIndicatorButtonsReportTheirClicks() {
        let view = HUDView(frame: NSRect(origin: .zero, size: RecordingHUD.size))
        var captures = 0
        var annotates = 0
        view.onCapture = { captures += 1 }
        view.onAnnotate = { annotates += 1 }
        view.setStatus(nil)
        view.setCaptureEnabled(true)
        let window = host(view)
        defer { window.close() }

        let buttons = descendants(of: view, as: CaptureIconButton.self)
        let pencil = buttons.first { $0.toolTip?.contains("Annotate") == true }
        let camera = buttons.first { $0.toolTip?.contains("screenshot") == true }
        camera?.performClick(nil)
        pencil?.performClick(nil)
        XCTAssertEqual(captures, 1)
        XCTAssertEqual(annotates, 1)
    }

    func testCameraStaysDeadUntilEnabled() {
        let view = HUDView(frame: NSRect(origin: .zero, size: RecordingHUD.size))
        var captures = 0
        view.onCapture = { captures += 1 }
        let window = host(view)
        defer { window.close() }
        let camera = descendants(of: view, as: CaptureIconButton.self)
            .first { $0.toolTip?.contains("screenshot") == true }
        XCTAssertEqual(camera?.isEnabled, false)
        camera?.performClick(nil)
        XCTAssertEqual(captures, 0)
        view.setCaptureEnabled(true)
        camera?.performClick(nil)
        XCTAssertEqual(captures, 1)
    }

    func testPencilShowsItsStateToVoiceOverAndTheEye() {
        let view = HUDView(frame: NSRect(origin: .zero, size: RecordingHUD.size))
        let window = host(view)
        defer { window.close() }
        let pencil = descendants(of: view, as: CaptureIconButton.self)
            .first { $0.toolTip?.contains("nnotat") == true }
        XCTAssertEqual(pencil?.isOn, false)
        view.setAnnotating(true, hasMarks: true)
        XCTAssertEqual(pencil?.isOn, true)
        XCTAssertEqual(pencil?.showsBadge, true)
        XCTAssertEqual(pencil?.accessibilityLabel(), "Finish annotating")
        view.setAnnotating(false, hasMarks: false)
        XCTAssertEqual(pencil?.accessibilityLabel(), "Annotate the screen")
    }

    func testPencilWaitsForTheStreamButCanAlwaysBeSwitchedOff() {
        let view = HUDView(frame: NSRect(origin: .zero, size: RecordingHUD.size))
        let window = host(view)
        defer { window.close() }
        let pencil = descendants(of: view, as: CaptureIconButton.self)
            .first { $0.toolTip?.contains("nnotat") == true }
        XCTAssertEqual(pencil?.isEnabled, false)  // nothing to take a shot of yet
        view.setCaptureEnabled(true)
        XCTAssertEqual(pencil?.isEnabled, true)
        view.setAnnotating(true, hasMarks: false)
        view.setCaptureEnabled(false)  // the stream dies mid-annotation
        XCTAssertEqual(pencil?.isEnabled, true)  // still there to switch off
        view.setAnnotating(false, hasMarks: false)
        XCTAssertEqual(pencil?.isEnabled, false)
    }

    func testToolBarFitsAndReportsEveryChoice() {
        let bar = AnnotationToolbarView(frame: NSRect(origin: .zero, size: AnnotationToolbarView.size))
        var tools: [AnnotationTool] = []
        var colors: [AnnotationColor] = []
        var undone = 0
        var cleared = 0
        var done = 0
        bar.onTool = { tools.append($0) }
        bar.onColor = { colors.append($0) }
        bar.onUndo = { undone += 1 }
        bar.onClear = { cleared += 1 }
        bar.onDone = { done += 1 }
        let window = host(bar)
        defer { window.close() }

        let buttons = descendants(of: bar, as: CaptureIconButton.self)
        let swatches = descendants(of: bar, as: ColorSwatchButton.self)
        XCTAssertEqual(buttons.count, 7)  // four tools, undo, clear, done
        XCTAssertEqual(swatches.count, 4)
        for view in buttons as [NSView] + swatches as [NSView] {
            XCTAssertTrue(bar.bounds.contains(frame(of: view, in: bar)), "\(view) is clipped")
        }

        bar.show(tool: .pen, color: .red, canUndo: true)
        for button in buttons { button.performClick(nil) }
        for swatch in swatches { swatch.performClick(nil) }
        XCTAssertEqual(Set(tools), Set(AnnotationTool.allCases))
        XCTAssertEqual(colors, AnnotationColor.palette)
        XCTAssertEqual([undone, cleared, done], [1, 1, 1])
    }

    func testUndoAndClearAreDeadWithNothingDrawn() {
        let bar = AnnotationToolbarView(frame: NSRect(origin: .zero, size: AnnotationToolbarView.size))
        var undone = 0
        bar.onUndo = { undone += 1 }
        let window = host(bar)
        defer { window.close() }
        bar.show(tool: .pen, color: .red, canUndo: false)
        let undo = descendants(of: bar, as: CaptureIconButton.self).first { $0.toolTip == "Undo" }
        XCTAssertEqual(undo?.isEnabled, false)
        undo?.performClick(nil)
        XCTAssertEqual(undone, 0)
    }
}
