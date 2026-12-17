import AppKit

/// Renders real UI views with synthetic values; never requests capture access.
@main
struct UIPreview {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let canvas = PreviewCanvas(frame: NSRect(x: 0, y: 0, width: 920, height: 700))
        let window = NSWindow(contentRect: canvas.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = canvas

        let size = RecordingHUD.size
        // (status, shots, elapsed seconds, annotating, marks, live)
        typealias State = (String?, Int, Double, Bool, Bool, HUDView.LiveState)
        let states: [State] = [
            (nil, 1234, 43323, false, false, .off),
            ("Preparing screenshots…", 0, 3, false, false, .off),
            ("Loading voice…", 0, 9, false, false, .preparing),
            ("Screenshots unavailable", 0, 38, false, false, .unavailable),
            (nil, 7, 1810, true, true, .on),
        ]
        for (i, state) in states.enumerated() {
            let view = HUDView(frame: CGRect(x: 52, y: 330 - CGFloat(i) * 58, width: size.width, height: size.height))
            view.setStatus(state.0)
            view.setShots(state.1)
            view.setElapsed(state.2)
            view.setCaptureEnabled(state.0 == nil || state.0 == "Loading voice…")
            view.setAnnotating(state.3, hasMarks: state.4)
            view.setLive(state.5)
            for n in 0..<40 { view.push(level: Float(0.1 + 0.8 * abs(sin(Double(n) * 0.34)))) }
            canvas.addSubview(view)
        }

        // The indicator attached to a region, with the annotation toolbar under it.
        let region = CGRect(x: 470, y: 330, width: 400, height: 320)
        let attached = HUDView(frame: RegionGeometry.hudFrame(below: region, size: size, in: canvas.bounds))
        attached.setStatus(nil)
        attached.setShots(3)
        attached.setCaptureEnabled(true)
        attached.setElapsed(148)
        attached.setAnnotating(true, hasMarks: true)
        attached.setLive(.on)
        for n in 0..<40 { attached.push(level: Float(0.1 + 0.65 * abs(sin(Double(n) * 0.23)))) }
        canvas.addSubview(attached)
        let toolbarSize = AnnotationToolbarView.size
        let toolbar = AnnotationToolbarView(
            frame: RegionGeometry.toolbarFrame(attachedTo: attached.frame, size: toolbarSize, in: canvas.bounds))
        toolbar.show(tool: .arrow, color: .yellow, canUndo: true)
        canvas.addSubview(toolbar)
        canvas.region = region

        canvas.layoutSubtreeIfNeeded()
        guard let bitmap = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds) else { throw PreviewError.render }
        canvas.cacheDisplay(in: canvas.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw PreviewError.render }
        let path = CommandLine.arguments.dropFirst().first ?? "build/ui-preview.png"
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png.write(to: url)
        print(url.path)
    }
    enum PreviewError: Error { case render }
}

private final class PreviewCanvas: NSView {
    var region = CGRect.zero

    override func draw(_ dirtyRect: NSRect) {
        NSColor(srgbRed: 0.065, green: 0.07, blue: 0.08, alpha: 1).setFill()
        bounds.fill()
        draw("Capture", at: CGPoint(x: 52, y: 636), size: 30, color: CaptureTheme.ink)
        draw("A quieter surface for a clearer record.", at: CGPoint(x: 52, y: 606), size: 14, color: CaptureTheme.secondary)
        draw("RECORDING INDICATOR", at: CGPoint(x: 52, y: 408), size: 10, color: CaptureTheme.muted)
        draw("Ready, preparing, voice loading, unavailable, annotating + live", at: CGPoint(x: 52, y: 388), size: 12, color: CaptureTheme.secondary)
        NSColor(srgbRed: 0.19, green: 0.21, blue: 0.24, alpha: 1).setFill()
        NSBezierPath(roundedRect: region, xRadius: 12, yRadius: 12).fill()
        draw("Your capture region", at: CGPoint(x: region.minX + 28, y: region.maxY - 44), size: 16, color: CaptureTheme.ink)
        draw("Marks drawn on screen go into the next capture.", at: CGPoint(x: region.minX + 28, y: region.maxY - 70), size: 12, color: CaptureTheme.secondary)
        for i in 0..<5 {
            NSColor.white.withAlphaComponent(0.055).setFill()
            NSBezierPath(roundedRect: CGRect(x: region.minX + 28, y: region.maxY - 118 - CGFloat(i) * 28, width: 270 - CGFloat(i) * 25, height: 7), xRadius: 3, yRadius: 3).fill()
        }
        // Sample marks, drawn by the same painter the overlay and the saved shot use.
        // The painter works in a top-left, y-down space: flip into it.
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.translateBy(x: region.minX, y: region.maxY)
        context.scaleBy(x: 1, y: -1)
        let h = region.height
        _ = h
        StrokePainter.draw(Stroke(tool: .highlighter, color: .yellow, points: [CGPoint(x: 26, y: 112), CGPoint(x: 150, y: 110), CGPoint(x: 290, y: 114)]), in: context)
        StrokePainter.draw(Stroke(tool: .box, color: .red, points: [CGPoint(x: 20, y: 98), CGPoint(x: 300, y: 128)]), in: context)
        StrokePainter.draw(Stroke(tool: .arrow, color: .blue, points: [CGPoint(x: 330, y: 230), CGPoint(x: 240, y: 140)]), in: context)
        StrokePainter.draw(Stroke(tool: .pen, color: .green, points: [CGPoint(x: 40, y: 220), CGPoint(x: 70, y: 200), CGPoint(x: 110, y: 214), CGPoint(x: 150, y: 196), CGPoint(x: 190, y: 212)]), in: context)
        context.restoreGState()
        draw("Indicator + annotation toolbar", at: CGPoint(x: region.minX + 4, y: 64), size: 11, color: CaptureTheme.muted)
    }

    private func draw(_ text: String, at point: CGPoint, size: CGFloat, color: NSColor) {
        (text as NSString).draw(at: point, withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: color])
    }
}
