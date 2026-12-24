import AppKit
import QuickFilesCore

/// The row of tabs above a pane. Hidden while there is only one tab.
final class TabBarView: FillView {
    var onSelect: (Int) -> Void = { _ in }
    var onClose: (Int) -> Void = { _ in }
    var onNew: () -> Void = {}
    var onDrop: (_ sources: [URL], _ folder: URL, TransferKind) -> Void = { _, _, _ in }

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

    func update(folders: [URL], selected: Int) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, folder) in folders.enumerated() {
            let tab = TabItemView(folder: folder, number: index + 1, isSelected: index == selected)
            tab.onSelect = { [weak self] in self?.onSelect(index) }
            tab.onClose = { [weak self] in self?.onClose(index) }
            tab.onDrop = { [weak self] in self?.onDrop($0, folder, $1) }
            stack.addArrangedSubview(tab)
        }
        isHidden = folders.count < 2
    }

    @objc private func newTab() { onNew() }
}

private final class TabItemView: FillView {
    var onSelect: () -> Void = {}
    var onClose: () -> Void = {}
    var onDrop: ([URL], TransferKind) -> Void = { _, _ in }
    private let folder: URL
    private let isSelected: Bool
    private var isDropTarget = false {
        didSet { color = isDropTarget ? Theme.selection : isSelected ? Theme.chrome : Theme.chromeInactive }
    }
    private var springTimer: Timer?

    override var mouseDownCanMoveWindow: Bool { false }

    init(folder: URL, number: Int, isSelected: Bool) {
        self.folder = folder
        self.isSelected = isSelected
        super.init(isSelected ? Theme.chrome : Theme.chromeInactive)
        toolTip = folder.path
        registerForDraggedTypes([.fileURL])

        // The number is the tab's shortcut: ⌘1 to ⌘9.
        let shortcut = NSTextField(labelWithString: number < 10 ? "\(number)" : "")
        shortcut.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        shortcut.textColor = isSelected ? Theme.accent : Theme.dim
        let label = NSTextField(labelWithString: folder.displayName)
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
        // Weaker than what holds the panes' widths (250), so tabs shrink instead of pushing the divider.
        preferredWidth.priority = .init(240)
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
        setAccessibilityLabel(folder.displayName)
        setAccessibilityValue(isSelected ? 1 : 0)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) { onSelect() }
    override func otherMouseDown(with event: NSEvent) { onClose() }
    override func accessibilityPerformPress() -> Bool { onSelect(); return true }

    @objc private func closeTab() { onClose() }

    // MARK: Dropping files

    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation {
        if !isSelected {
            // Resting on a tab opens it, so files can go into one of its folders.
            let timer = Timer(timeInterval: 0.8, repeats: false) { [weak self] _ in self?.onSelect() }
            RunLoop.main.add(timer, forMode: .common)
            springTimer = timer
        }
        return draggingUpdated(info)
    }

    override func draggingUpdated(_ info: NSDraggingInfo) -> NSDragOperation {
        let kind = FileDrop.kind(of: info, into: folder)
        if isDropTarget != (kind != nil) { isDropTarget = kind != nil }
        return kind?.dragOperation ?? []
    }

    override func draggingExited(_ info: NSDraggingInfo?) { endDrag() }
    override func draggingEnded(_ info: NSDraggingInfo) { endDrag() }

    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        endDrag()
        guard let kind = FileDrop.kind(of: info, into: folder) else { return false }
        let sources = FileClipboard.urls(on: info.draggingPasteboard)
        DispatchQueue.main.async { [onDrop] in onDrop(sources, kind) }
        return true
    }

    private func endDrag() {
        springTimer?.invalidate()
        springTimer = nil
        isDropTarget = false
    }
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
