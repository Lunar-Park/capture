import CoreGraphics
import Foundation

/// What a drag draws. Freehand tools keep every point; shapes keep only the
/// two corners.
enum AnnotationTool: String, CaseIterable, Sendable {
    case pen, highlighter, arrow, box

    var label: String {
        switch self {
        case .pen: return "Pen"
        case .highlighter: return "Highlighter"
        case .arrow: return "Arrow"
        case .box: return "Box"
        }
    }

    /// SF Symbol shown on the toolbar button.
    var symbol: String {
        switch self {
        case .pen: return "scribble"
        case .highlighter: return "highlighter"
        case .arrow: return "arrow.up.right"
        case .box: return "rectangle"
        }
    }

    /// Stroke width in points.
    var width: CGFloat {
        switch self {
        case .pen: return 3
        case .highlighter: return 16
        case .arrow: return 3.5
        case .box: return 3
        }
    }

    var isShape: Bool { self == .arrow || self == .box }
}

struct AnnotationColor: Sendable, Equatable {
    let name: String
    let red: CGFloat
    let green: CGFloat
    let blue: CGFloat

    static let red = AnnotationColor(name: "Red", red: 1.0, green: 0.27, blue: 0.23)
    static let yellow = AnnotationColor(name: "Yellow", red: 1.0, green: 0.84, blue: 0.04)
    static let blue = AnnotationColor(name: "Blue", red: 0.04, green: 0.52, blue: 1.0)
    static let green = AnnotationColor(name: "Green", red: 0.19, green: 0.82, blue: 0.35)
    static let palette = [red, yellow, blue, green]

    func cgColor(alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }
}

/// One mark. Points are in the capture region's own space: points, origin
/// top-left, y down, so a stroke lines up with the frame it is drawn onto.
struct Stroke: Sendable, Equatable {
    var tool: AnnotationTool
    var color: AnnotationColor
    var points: [CGPoint]

    var width: CGFloat { tool.width }
    /// The highlighter is translucent; everything else is solid.
    var alpha: CGFloat { tool == .highlighter ? 0.4 : 1 }
}

/// The marks on screen, plus the one being drawn. Pure value logic, so the
/// drawing rules are unit-tested without a window.
struct AnnotationStore: Equatable, Sendable {
    /// A move smaller than this adds no point to a freehand stroke.
    static let minimumStep: CGFloat = 1.2

    private(set) var strokes: [Stroke] = []
    private(set) var current: Stroke?

    var isEmpty: Bool { strokes.isEmpty && current == nil }

    /// Everything to draw or capture, oldest first, the stroke in progress last.
    var all: [Stroke] { current.map { strokes + [$0] } ?? strokes }

    mutating func begin(tool: AnnotationTool, color: AnnotationColor, at point: CGPoint) {
        finishCurrent()
        current = Stroke(tool: tool, color: color, points: [point])
    }

    mutating func extend(to point: CGPoint) {
        guard var stroke = current else { return }
        if stroke.tool.isShape {
            stroke.points = [stroke.points[0], point]
        } else if let last = stroke.points.last,
            hypot(point.x - last.x, point.y - last.y) >= Self.minimumStep
        {
            stroke.points.append(point)
        }
        current = stroke
    }

    mutating func end() {
        finishCurrent()
    }

    /// Drop the newest mark, or the one being drawn.
    mutating func undo() {
        if current != nil {
            current = nil
        } else if !strokes.isEmpty {
            strokes.removeLast()
        }
    }

    mutating func clear() {
        strokes.removeAll()
        current = nil
    }

    private mutating func finishCurrent() {
        if let stroke = current { strokes.append(stroke) }
        current = nil
    }
}

/// Turns a stroke into geometry and paints it. One implementation serves the
/// on-screen overlay and the saved screenshot, so what you see while drawing
/// is what the capture holds.
enum StrokePainter {
    /// Barb length of an arrow head, as a multiple of the line width.
    private static let headScale: CGFloat = 4.5
    private static let headSpread: CGFloat = 0.5  // radians, about 29°

    static func path(for stroke: Stroke) -> CGPath {
        let points = stroke.points
        let path = CGMutablePath()
        guard let first = points.first else { return path }

        switch stroke.tool {
        case .pen, .highlighter:
            path.move(to: first)
            if points.count == 1 {
                path.addLine(to: first)  // zero length: a dot, thanks to the cap
            } else if points.count == 2 {
                path.addLine(to: points[1])
            } else {
                // Quadratic curves through the midpoints smooth the jitter of
                // a mouse or trackpad without lagging behind the pointer.
                for i in 1..<(points.count - 1) {
                    let mid = CGPoint(
                        x: (points[i].x + points[i + 1].x) / 2,
                        y: (points[i].y + points[i + 1].y) / 2)
                    path.addQuadCurve(to: mid, control: points[i])
                }
                path.addLine(to: points[points.count - 1])
            }
        case .arrow:
            path.move(to: first)
            guard let last = points.last, points.count >= 2 else {
                path.addLine(to: first)
                return path
            }
            path.addLine(to: last)
            let length = hypot(last.x - first.x, last.y - first.y)
            guard length >= 8 else { return path }
            let head = min(stroke.width * headScale, length * 0.6)
            let back = atan2(first.y - last.y, first.x - last.x)
            for side in [-headSpread, headSpread] {
                path.move(to: last)
                path.addLine(
                    to: CGPoint(
                        x: last.x + head * cos(back + side), y: last.y + head * sin(back + side)))
            }
        case .box:
            guard let last = points.last, points.count >= 2 else {
                path.move(to: first)
                path.addLine(to: first)
                return path
            }
            let rect = CGRect(
                x: min(first.x, last.x), y: min(first.y, last.y),
                width: abs(first.x - last.x), height: abs(first.y - last.y))
            guard rect.width > 0, rect.height > 0 else {
                path.move(to: first)
                path.addLine(to: last)
                return path
            }
            path.addRoundedRect(
                in: rect, cornerWidth: min(4, rect.width / 2), cornerHeight: min(4, rect.height / 2))
        }
        return path
    }

    /// Paint `stroke` into `context`, whose space is already points with the
    /// origin at the top-left (y down).
    static func draw(_ stroke: Stroke, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setStrokeColor(stroke.color.cgColor(alpha: stroke.alpha))
        context.setLineWidth(stroke.width)
        context.setLineCap(stroke.tool == .highlighter ? .square : .round)
        context.setLineJoin(.round)
        context.addPath(path(for: stroke))
        context.strokePath()
    }
}

/// Draws marks onto a captured frame.
enum AnnotationRenderer {
    /// A copy of `image` with `strokes` painted over it, or nil when there is
    /// nothing to draw or no bitmap could be made. `regionSize` is the size of
    /// the captured region in points, the space the strokes are in; the
    /// frame's pixels may be a multiple of it (Retina).
    static func render(_ strokes: [Stroke], onto image: CGImage, regionSize: CGSize) -> CGImage? {
        guard !strokes.isEmpty, regionSize.width > 0, regionSize.height > 0 else { return nil }
        let width = image.width
        let height = image.height
        let bitmap =
            CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let context =
            image.colorSpace.flatMap {
                CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                    space: $0, bitmapInfo: bitmap)
            }
            ?? CGColorSpace(name: CGColorSpace.sRGB).flatMap {
                CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                    space: $0, bitmapInfo: bitmap)
            }
        guard let context else { return nil }

        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // Strokes are points with y down; the bitmap is pixels with y up.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: CGFloat(width) / regionSize.width, y: -CGFloat(height) / regionSize.height)
        for stroke in strokes { StrokePainter.draw(stroke, in: context) }
        return context.makeImage()
    }
}
