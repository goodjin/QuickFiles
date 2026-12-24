import AppKit
import QuickFilesCore

/// The row of tabs above a pane. Hidden while there is only one tab.
final class TabBarView: NSView {
    var onSelect: (Int) -> Void = { _ in }
    var onClose: (Int) -> Void = { _ in }
    var onNew: () -> Void = {}
    var onDrop: (_ sources: [URL], _ folder: URL, TransferKind) -> Void = { _, _, _ in }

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

    func update(folders: [URL], selected: Int) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, folder) in folders.enumerated() {
            let tab = TabItemView(folder: folder, isSelected: index == selected)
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
    private let close: NSButton
    private var isDropTarget = false { didSet { updateFill() } }
    private var springTimer: Timer?
    private var isHovered = false { didSet { updateFill() } }

    init(folder: URL, isSelected: Bool) {
        self.folder = folder
        self.isSelected = isSelected
        let title = folder.displayName
        close = .symbol("xmark", "关闭标签页", target: NSNull(), action: #selector(closeTab), size: 9)
        super.init(radius: Look.radius - 2)
        close.target = self
        close.alphaValue = 0
        toolTip = folder.path
        registerForDraggedTypes([.fileURL])
        updateFill()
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
        // Weaker than what holds the panes' widths (250), so tabs shrink instead of pushing the divider or the window.
        let labelEnd = label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24)
        labelEnd.priority = .init(230)
        let labelLimit = label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4)
        labelLimit.priority = .init(240)
        label.setContentHuggingPriority(.init(1), for: .horizontal)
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
        isHovered = hovered
        close.alphaValue = hovered ? 1 : 0
    }

    private func updateFill() {
        fill = isDropTarget ? .selectedContentBackgroundColor.withAlphaComponent(0.35)
            : isSelected ? Look.raised : isHovered ? Look.hover : .clear
    }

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
        button.refusesFirstResponder = true
        button.toolTip = label
        button.setAccessibilityLabel(label)
        return button
    }
}
