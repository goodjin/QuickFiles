import AppKit

/// The row of tabs above a pane. Hidden while there is only one tab.
final class TabBarView: NSView {
    var onSelect: (Int) -> Void = { _ in }
    var onClose: (Int) -> Void = { _ in }
    var onNew: () -> Void = {}

    private let stack = NSStackView()
    private let well = FillView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        stack.spacing = 2
        stack.distribution = .fillEqually
        let add = NSButton.symbol("plus", "新建标签页", target: self, action: #selector(newTab))
        well.fill = Look.well
        for view in [well, stack, add] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 34),
            well.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Look.margin),
            well.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            well.heightAnchor.constraint(equalToConstant: Look.controlHeight),
            stack.leadingAnchor.constraint(equalTo: well.leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(equalTo: well.trailingAnchor, constant: -2),
            stack.topAnchor.constraint(equalTo: well.topAnchor, constant: 2),
            stack.bottomAnchor.constraint(equalTo: well.bottomAnchor, constant: -2),
            add.leadingAnchor.constraint(equalTo: well.trailingAnchor, constant: 4),
            add.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Look.margin),
            add.centerYAnchor.constraint(equalTo: well.centerYAnchor),
            add.widthAnchor.constraint(equalToConstant: 24),
        ])
        setAccessibilityRole(.tabGroup)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(titles: [String], tooltips: [String], selected: Int) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, title) in titles.enumerated() {
            let tab = TabItemView(title: title, isSelected: index == selected)
            tab.toolTip = tooltips[index]
            tab.onSelect = { [weak self] in self?.onSelect(index) }
            tab.onClose = { [weak self] in self?.onClose(index) }
            stack.addArrangedSubview(tab)
        }
        isHidden = titles.count < 2
    }

    @objc private func newTab() { onNew() }
}

private final class TabItemView: FillView {
    var onSelect: () -> Void = {}
    var onClose: () -> Void = {}
    private let isSelected: Bool
    private let close: NSButton

    init(title: String, isSelected: Bool) {
        self.isSelected = isSelected
        close = .symbol("xmark", "关闭标签页", target: NSNull(), action: #selector(closeTab), size: 9)
        super.init(radius: Look.radius - 2)
        close.target = self
        close.alphaValue = 0
        fill = isSelected ? Look.raised : .clear
        if isSelected {
            shadow = NSShadow()
            layer?.shadowOpacity = 0.14
            layer?.shadowRadius = 1.5
            layer?.shadowOffset = CGSize(width: 0, height: -0.5)
        }

        let label = NSTextField(labelWithString: title)
        label.lineBreakMode = .byTruncatingMiddle
        label.alignment = .center
        label.font = .systemFont(ofSize: 12, weight: isSelected ? .medium : .regular)
        label.textColor = isSelected ? .labelColor : .secondaryLabelColor
        label.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        for view in [label, close] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        // Below the window's own resistance (500), so that crowded tabs shrink instead of widening the window.
        let labelEnd = label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24)
        labelEnd.priority = .init(480)
        let labelLimit = label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4)
        labelLimit.priority = .init(490)
        NSLayoutConstraint.activate([
            labelEnd,
            labelLimit,
            close.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            close.centerYAnchor.constraint(equalTo: centerYAnchor),
            close.widthAnchor.constraint(equalToConstant: 18),
            label.leadingAnchor.constraint(equalTo: close.trailingAnchor, constant: 2),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(title)
        setAccessibilityValue(isSelected ? 1 : 0)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
        // A tab bar rebuilt under the pointer gets no "entered" event.
        if let window { setHovered(bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))) }
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    private func setHovered(_ hovered: Bool) {
        close.alphaValue = hovered ? 1 : 0
        if !isSelected { fill = hovered ? Look.hover : .clear }
    }

    override func mouseDown(with event: NSEvent) { onSelect() }
    override func otherMouseDown(with event: NSEvent) { onClose() }
    override func accessibilityPerformPress() -> Bool { onSelect(); return true }

    @objc private func closeTab() { onClose() }
}

extension NSButton {
    static func symbol(_ name: String, _ label: String, target: AnyObject, action: Selector, size: CGFloat = 12) -> NSButton {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: label)!
            .withSymbolConfiguration(.init(pointSize: size, weight: .medium))!
        let button = NSButton(image: image, target: target, action: action)
        button.isBordered = false
        button.refusesFirstResponder = true
        button.toolTip = label
        button.setAccessibilityLabel(label)
        return button
    }
}
