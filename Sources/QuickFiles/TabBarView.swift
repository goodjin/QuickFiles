import AppKit

/// The row of tabs above a pane. Hidden while there is only one tab.
final class TabBarView: FillView {
    var onSelect: (Int) -> Void = { _ in }
    var onClose: (Int) -> Void = { _ in }
    var onNew: () -> Void = {}

    private let stack = NSStackView()

    private lazy var stackLeading = stack.leadingAnchor.constraint(equalTo: leadingAnchor)

    /// Keeps clear of the window buttons.
    var leadingInset: CGFloat {
        get { stackLeading.constant }
        set { stackLeading.constant = newValue }
    }

    init() {
        super.init(Theme.sidebar)
        stack.spacing = 1
        stack.distribution = .fillEqually
        let add = NSButton.symbol("plus", "新建标签页", target: self, action: #selector(newTab))
        for view in [stack, add] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 24),
            stackLeading,
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            add.leadingAnchor.constraint(equalTo: stack.trailingAnchor, constant: 4),
            add.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
            add.centerYAnchor.constraint(equalTo: centerYAnchor),
            add.widthAnchor.constraint(equalToConstant: 24),
        ])
        setAccessibilityRole(.tabGroup)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(titles: [String], tooltips: [String], selected: Int) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, title) in titles.enumerated() {
            let tab = TabItemView(title: title, number: index + 1, isSelected: index == selected)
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

    override var mouseDownCanMoveWindow: Bool { false }

    init(title: String, number: Int, isSelected: Bool) {
        self.isSelected = isSelected
        super.init(isSelected ? Theme.chrome : Theme.chromeInactive)

        // The number is the tab's shortcut: ⌘1 to ⌘9.
        let shortcut = NSTextField(labelWithString: number < 10 ? "\(number)" : "")
        shortcut.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        shortcut.textColor = isSelected ? Theme.accent : Theme.dim
        let label = NSTextField(labelWithString: title)
        label.lineBreakMode = .byTruncatingMiddle
        label.font = isSelected ? Theme.strongLabel : Theme.label
        label.textColor = isSelected ? Theme.text : Theme.dim
        label.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        label.setContentHuggingPriority(.init(1), for: .horizontal)
        shortcut.setContentHuggingPriority(.required, for: .horizontal)
        let close = NSButton.symbol("xmark", "关闭标签页", target: self, action: #selector(closeTab), size: 9)
        for view in [shortcut, label, close] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let preferredWidth = widthAnchor.constraint(equalToConstant: 150)
        // Stronger than hugging, yet weak enough not to widen the window when tabs run out of room.
        preferredWidth.priority = .init(480)
        NSLayoutConstraint.activate([
            preferredWidth,
            shortcut.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.inset),
            shortcut.centerYAnchor.constraint(equalTo: centerYAnchor),
            close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
            close.centerYAnchor.constraint(equalTo: centerYAnchor),
            close.widthAnchor.constraint(equalToConstant: 18),
            label.leadingAnchor.constraint(equalTo: shortcut.trailingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: close.leadingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(title)
        setAccessibilityValue(isSelected ? 1 : 0)
    }

    required init?(coder: NSCoder) { fatalError() }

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
        button.contentTintColor = Theme.dim
        button.refusesFirstResponder = true
        button.toolTip = label
        button.setAccessibilityLabel(label)
        return button
    }
}
