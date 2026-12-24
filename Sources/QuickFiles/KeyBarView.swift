import AppKit

/// The strip along the bottom of the window: common actions with their keys, also clickable.
final class KeyBarView: FillView {
    struct Hint {
        let key: String
        let title: String
        let action: Selector
    }

    private var buttons: [KeyHintButton] = []

    init(_ hints: [Hint], target: AnyObject) {
        super.init(Theme.chrome)
        buttons = hints.map { KeyHintButton($0, target: target) }
        let stack = NSStackView(views: buttons)
        stack.spacing = 2
        stack.distribution = .gravityAreas
        // When the window is narrow the last hints go first.
        stack.setClippingResistancePriority(.init(1), for: .horizontal)
        for (index, button) in buttons.enumerated() {
            stack.setVisibilityPriority(.init(Float(900 - index)), for: button)
        }
        let line = FillView(Theme.line)
        for view in [stack, line] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 26),
            line.topAnchor.constraint(equalTo: topAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.heightAnchor.constraint(equalToConstant: 1),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(isAvailable: (Selector) -> Bool) {
        for button in buttons { button.isEnabled = isAvailable(button.action!) }
    }
}

private final class KeyHintButton: NSButton {
    private let key: NSAttributedString
    private let caption: NSAttributedString
    private var isHovered = false { didSet { needsDisplay = true } }

    init(_ hint: KeyBarView.Hint, target: AnyObject) {
        key = NSAttributedString(string: hint.key, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: Theme.accent,
        ])
        caption = NSAttributedString(string: hint.title, attributes: [.font: Theme.label, .foregroundColor: Theme.text])
        super.init(frame: .zero)
        self.target = target
        action = hint.action
        title = hint.title
        isBordered = false
        refusesFirstResponder = true
        setAccessibilityLabel("\(hint.title)，\(hint.key)")
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    private var keycapWidth: CGFloat { max(ceil(key.size().width) + 8, 18) }

    override var intrinsicContentSize: NSSize {
        NSSize(width: keycapWidth + ceil(caption.size().width) + 14, height: 20)
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.current?.cgContext.setAlpha(isEnabled ? 1 : 0.4)
        if isEnabled, isHovered || isHighlighted {
            Theme.idleSelection.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill()
        }
        let cap = NSRect(x: 3, y: bounds.midY - 8, width: keycapWidth, height: 16)
        Theme.keycap.setFill()
        NSBezierPath(roundedRect: cap, xRadius: 3, yRadius: 3).fill()
        let keySize = key.size(), captionSize = caption.size()
        key.draw(at: NSPoint(x: cap.midX - keySize.width / 2, y: bounds.midY - keySize.height / 2))
        caption.draw(at: NSPoint(x: cap.maxX + 5, y: bounds.midY - captionSize.height / 2))
    }
}
