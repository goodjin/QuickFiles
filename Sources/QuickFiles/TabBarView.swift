import AppKit
import QuickFilesCore

/// The row of tabs above a pane. Hidden while there is only one tab.
final class TabBarView: NSView {
    var onSelect: (Int) -> Void = { _ in }
    var onClose: (Int) -> Void = { _ in }
    var onNew: () -> Void = {}
    var onDrop: (_ sources: [URL], _ folder: URL, TransferKind) -> Void = { _, _, _ in }

    /// Room for a readable title; more tabs than fit scroll.
    static let minTabWidth: CGFloat = 96

    private let stack = NSStackView()
    private let well = FillView()
    private let scroll = TabScrollView()
    private var selected = 0
    private var revealedWidth: CGFloat?

    override init(frame: NSRect) {
        super.init(frame: frame)
        stack.spacing = 2
        stack.distribution = .fillEqually
        let add = NSButton.symbol("plus", "新建标签页", target: self, action: #selector(newTab))
        well.fill = Look.well
        for view in [well, scroll, add] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        scroll.drawsBackground = false
        scroll.horizontalScrollElasticity = .none
        scroll.verticalScrollElasticity = .none
        scroll.automaticallyAdjustsContentInsets = false
        scroll.registerForDraggedTypes([.fileURL])
        scroll.onDrop = { [weak self] in self?.onDrop($0, $1, $2) }
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = stack
        let clip = scroll.contentView
        let fit = stack.widthAnchor.constraint(equalTo: clip.widthAnchor)
        fit.priority = .init(200)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 34),
            well.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Look.margin),
            well.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            well.heightAnchor.constraint(equalToConstant: Look.controlHeight),
            scroll.leadingAnchor.constraint(equalTo: well.leadingAnchor, constant: 2),
            scroll.trailingAnchor.constraint(equalTo: well.trailingAnchor, constant: -2),
            scroll.topAnchor.constraint(equalTo: well.topAnchor, constant: 2),
            scroll.bottomAnchor.constraint(equalTo: well.bottomAnchor, constant: -2),
            stack.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            stack.topAnchor.constraint(equalTo: clip.topAnchor),
            stack.bottomAnchor.constraint(equalTo: clip.bottomAnchor),
            stack.widthAnchor.constraint(greaterThanOrEqualTo: clip.widthAnchor),
            fit,
            add.leadingAnchor.constraint(equalTo: well.trailingAnchor, constant: 4),
            add.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Look.margin),
            add.centerYAnchor.constraint(equalTo: well.centerYAnchor),
            add.widthAnchor.constraint(equalToConstant: 24),
        ])
        setAccessibilityRole(.tabGroup)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(folders: [URL], selected: Int) {
        if selected != self.selected || folders.count != stack.arrangedSubviews.count { revealedWidth = nil }
        self.selected = selected
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, folder) in folders.enumerated() {
            let tab = TabItemView(folder: folder, isSelected: index == selected)
            tab.onSelect = { [weak self] in self?.onSelect(index) }
            tab.onClose = { [weak self] in self?.onClose(index) }
            tab.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.minTabWidth).isActive = true
            stack.addArrangedSubview(tab)
        }
        isHidden = folders.count < 2
        needsLayout = true
    }

    /// Keeps the selected tab in sight after switching tabs or resizing, but leaves the user's own scrolling alone.
    override func layout() {
        super.layout()
        guard revealedWidth != bounds.width, stack.arrangedSubviews.indices.contains(selected) else { return }
        revealedWidth = bounds.width
        scroll.layoutSubtreeIfNeeded()
        let tab = stack.arrangedSubviews[selected]
        tab.scrollToVisible(tab.bounds)
    }

    @objc private func newTab() { onNew() }
}

/// The row of tabs, scrolling when they don't fit. It takes file drags for all its tabs, because the tab under
/// a still pointer changes as the row scrolls.
final class TabScrollView: NSScrollView {
    var onDrop: (_ sources: [URL], _ folder: URL, TransferKind) -> Void = { _, _, _ in }
    /// Where files are being held, in window coordinates.
    lazy var dragLocation: () -> NSPoint = { [weak self] in self?.window?.mouseLocationOutsideOfEventStream ?? .zero }

    private weak var target: TabItemView?
    private var restingSince = Date.distantFuture
    private var dragTimer: Timer?

    /// Scrolls sideways with a plain mouse wheel too.
    override func scrollWheel(with event: NSEvent) {
        guard event.scrollingDeltaX == 0, event.scrollingDeltaY != 0 else { return super.scrollWheel(with: event) }
        scroll(by: -event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 16))
    }

    @discardableResult
    private func scroll(by step: CGFloat) -> Bool {
        guard let documentView else { return false }
        let old = contentView.bounds.minX
        let x = min(max(old + step, 0), max(0, documentView.frame.width - contentView.bounds.width))
        guard x != old else { return false }
        contentView.scroll(to: NSPoint(x: x, y: 0))
        reflectScrolledClipView(contentView)
        return true
    }

    // MARK: Dropping files

    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation {
        endDrag()
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in self?.holdDrag(info) }
        RunLoop.main.add(timer, forMode: .common)
        dragTimer = timer
        return draggingUpdated(info)
    }

    override func draggingUpdated(_ info: NSDraggingInfo) -> NSDragOperation {
        aim(at: tab(at: info.draggingLocation), info)?.dragOperation ?? []
    }

    override func draggingExited(_ info: NSDraggingInfo?) { endDrag() }
    override func draggingEnded(_ info: NSDraggingInfo) { endDrag() }

    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        endDrag()
        guard let folder = tab(at: info.draggingLocation)?.folder, let kind = FileDrop.kind(of: info, into: folder) else { return false }
        let sources = FileClipboard.urls(on: info.draggingPasteboard)
        DispatchQueue.main.async { [onDrop] in onDrop(sources, folder, kind) }
        return true
    }

    /// Holding files near either end scrolls; resting on a tab opens it, so files can go into one of its folders.
    private func holdDrag(_ info: NSDraggingInfo) {
        let location = dragLocation()
        let x = convert(location, from: nil).x
        if x < 28 ? scroll(by: -5) : x > bounds.width - 28 && scroll(by: 5) { restingSince = Date() }
        let tab = tab(at: location)
        if tab !== target { aim(at: tab, info) }
        if let tab, !tab.isSelected, Date().timeIntervalSince(restingSince) >= 0.8 {
            restingSince = .distantFuture
            tab.onSelect()
        }
    }

    @discardableResult
    private func aim(at tab: TabItemView?, _ info: NSDraggingInfo) -> TransferKind? {
        if tab !== target {
            target?.isDropTarget = false
            target = tab
            restingSince = Date()
        }
        let kind = tab.flatMap { FileDrop.kind(of: info, into: $0.folder) }
        if let tab, tab.isDropTarget != (kind != nil) { tab.isDropTarget = kind != nil }
        return kind
    }

    private func tab(at location: NSPoint) -> TabItemView? {
        guard let stack = documentView as? NSStackView, bounds.contains(convert(location, from: nil)) else { return nil }
        let point = stack.convert(location, from: nil)
        return stack.arrangedSubviews.first { $0.frame.contains(point) } as? TabItemView
    }

    private func endDrag() {
        dragTimer?.invalidate()
        dragTimer = nil
        target?.isDropTarget = false
        target = nil
    }
}

final class TabItemView: FillView {
    var onSelect: () -> Void = {}
    var onClose: () -> Void = {}
    let folder: URL
    let isSelected: Bool
    private let close: NSButton
    var isDropTarget = false { didSet { updateFill() } }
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
