import AppKit

/// The tool palette that appears beside the recording indicator while
/// annotating: four tools, four inks, undo, clear, done.
final class AnnotationToolbarView: CaptureGlassView {
    static let size = CGSize(width: 356, height: 40)

    var onTool: ((AnnotationTool) -> Void)?
    var onColor: ((AnnotationColor) -> Void)?
    var onUndo: (() -> Void)?
    var onClear: (() -> Void)?
    var onDone: (() -> Void)?

    private var toolButtons: [AnnotationTool: CaptureIconButton] = [:]
    private var swatches: [ColorSwatchButton] = []
    private let undo = CaptureIconButton(symbol: "arrow.uturn.backward", label: "Undo")
    private let clear = CaptureIconButton(symbol: "trash", label: "Clear marks")
    private let done = CaptureIconButton(symbol: "checkmark", label: "Done annotating (Esc)")

    override init(frame: NSRect) {
        super.init(frame: frame)

        var views: [NSView] = []
        for tool in AnnotationTool.allCases {
            let button = CaptureIconButton(symbol: tool.symbol, label: tool.label)
            button.onPress = { [weak self] in self?.onTool?(tool) }
            toolButtons[tool] = button
            views.append(button)
        }
        views.append(Self.divider())
        for color in AnnotationColor.palette {
            let swatch = ColorSwatchButton(color)
            swatch.onPress = { [weak self] in self?.onColor?(color) }
            swatches.append(swatch)
            views.append(swatch)
        }
        views.append(Self.divider())
        undo.onPress = { [weak self] in self?.onUndo?() }
        clear.onPress = { [weak self] in self?.onClear?() }
        done.onPress = { [weak self] in self?.onDone?() }
        views += [undo, clear, done]

        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 4
        row.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            row.heightAnchor.constraint(equalToConstant: 28),
        ])
        for button in toolButtons.values + [undo, clear, done] {
            button.widthAnchor.constraint(equalToConstant: 28).isActive = true
            button.heightAnchor.constraint(equalToConstant: 28).isActive = true
        }
        for swatch in swatches {
            swatch.widthAnchor.constraint(equalToConstant: 22).isActive = true
            swatch.heightAnchor.constraint(equalToConstant: 22).isActive = true
        }
        show(tool: .pen, color: .red, canUndo: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Reflect the controller's state.
    func show(tool: AnnotationTool, color: AnnotationColor, canUndo: Bool) {
        for (candidate, button) in toolButtons { button.isOn = candidate == tool }
        for swatch in swatches { swatch.isChosen = swatch.swatch == color }
        undo.isEnabled = canUndo
        clear.isEnabled = canUndo
    }

    private static func divider() -> NSView {
        let line = NSView()
        line.wantsLayer = true
        line.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.13).cgColor
        line.translatesAutoresizingMaskIntoConstraints = false
        line.widthAnchor.constraint(equalToConstant: 1).isActive = true
        line.heightAnchor.constraint(equalToConstant: 16).isActive = true
        line.setAccessibilityElement(false)
        return line
    }
}
