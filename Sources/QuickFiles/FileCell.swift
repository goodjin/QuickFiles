import AppKit

/// A cell of the file list. It draws its text itself: a full screen of text fields takes longer than a frame to set up.
final class FileCell: NSTableCellView {
    private static let nameFont = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    private static let detailFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    /// Text sits where a centred label would put it.
    private static let nameLabel = labelMetrics(nameFont)
    private static let detailLabel = labelMetrics(detailFont)
    /// Sizes, dates and kinds repeat a lot between rows.
    private static let detailLines: NSCache<NSString, CTLine> = {
        let cache = NSCache<NSString, CTLine>()
        cache.countLimit = 2000
        return cache
    }()

    private let isName: Bool
    private let isRightAligned: Bool
    private(set) var text = ""
    private var icon: NSImage?
    private var line: CTLine?
    private(set) var editor: NSTextField?

    static func make(in table: NSTableView, column: NSTableColumn) -> FileCell {
        if let cell = table.makeView(withIdentifier: column.identifier, owner: nil) as? FileCell { return cell }
        let name = column.identifier.rawValue
        let cell = FileCell(isName: name == "name", isRightAligned: name == "size")
        cell.identifier = column.identifier
        return cell
    }

    private init(isName: Bool, isRightAligned: Bool) {
        self.isName = isName
        self.isRightAligned = isRightAligned
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ text: String, icon: NSImage? = nil) {
        endEditing(editor)
        guard text != self.text || icon !== self.icon else { return }
        if text != self.text { line = nil }
        self.text = text
        self.icon = icon
        needsDisplay = true
    }

    override func accessibilityValue() -> Any? { text }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { if backgroundStyle != oldValue { needsDisplay = true } }
    }

    // MARK: Drawing

    private var iconFrame: NSRect { NSRect(x: 2, y: ((bounds.height - 20) / 2).rounded(), width: 20, height: 20) }

    private var textFrame: NSRect {
        let left: CGFloat = isName ? 29 : 2
        return NSRect(x: left, y: 0, width: max(0, bounds.width - left - 2), height: bounds.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        if isName { icon?.draw(in: iconFrame) }
        guard editor == nil, !text.isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }
        let isSelected = backgroundStyle == .emphasized
        let selectedColor = NSColor.alternateSelectedControlTextColor.withAlphaComponent(isName ? 1 : 0.7)
        let color = isSelected ? selectedColor : isName ? .labelColor : .secondaryLabelColor
        drawText(in: context, color: color)
    }

    private func drawText(in context: CGContext, color: NSColor) {
        let font = isName ? Self.nameFont : Self.detailFont, frame = textFrame
        let label = isName ? Self.nameLabel : Self.detailLabel
        var line = self.line ?? makeLine(font)
        self.line = line
        var width = CTLineGetTypographicBounds(line, nil, nil, nil)
        if width > frame.width {
            guard let short = CTLineCreateTruncatedLine(line, frame.width, isName ? .middle : .end, Self.line("…", font)) else { return }
            line = short
            width = CTLineGetTypographicBounds(line, nil, nil, nil)
        }
        context.setFillColor(color.cgColor)
        context.textMatrix = .identity
        context.textPosition = CGPoint(
            x: isRightAligned ? frame.maxX - width : frame.minX,
            y: ((bounds.height - label.height) / 2).rounded() + label.baseline
        )
        CTLineDraw(line, context)
    }

    private func makeLine(_ font: NSFont) -> CTLine {
        if isName { return Self.line(text, font) }
        if let line = Self.detailLines.object(forKey: text as NSString) { return line }
        let line = Self.line(text, font)
        Self.detailLines.setObject(line, forKey: text as NSString)
        return line
    }

    private static func labelMetrics(_ font: NSFont) -> (height: CGFloat, baseline: CGFloat) {
        let label = NSTextField(labelWithString: "0")
        label.font = font
        label.sizeToFit()
        return (label.frame.height, label.baselineOffsetFromBottom)
    }

    private static func line(_ text: String, _ font: NSFont) -> CTLine {
        CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .font: font,
            .init(kCTForegroundColorFromContextAttributeName as String): true,
        ]))
    }

    override func setFrameSize(_ size: NSSize) {
        if size != frame.size { needsDisplay = true }
        super.setFrameSize(size)
    }

    // MARK: Renaming

    /// A field over the name, for as long as it is being edited.
    func beginEditing() -> NSTextField {
        endEditing(editor)
        let field = NSTextField(labelWithString: text)
        field.font = Self.nameFont
        field.lineBreakMode = .byTruncatingMiddle
        field.isEditable = true
        // Labels are created with this off, which leaves typing without undo.
        field.cell?.allowsUndo = true
        let height = field.intrinsicContentSize.height
        field.frame = NSRect(x: 27, y: ((bounds.height - height) / 2).rounded(), width: max(0, bounds.width - 27), height: height)
        field.autoresizingMask = [.width]
        addSubview(field)
        editor = field
        needsDisplay = true
        return field
    }

    /// Does nothing when another edit has started since.
    func endEditing(_ field: NSTextField?) {
        guard let field, field === editor else { return }
        editor = nil
        field.removeFromSuperview()
        needsDisplay = true
    }

    // MARK: Dragging

    override var draggingImageComponents: [NSDraggingImageComponent] {
        guard isName else { return [] }
        let image = NSDraggingImageComponent(key: .icon)
        image.contents = icon
        image.frame = iconFrame
        let label = NSDraggingImageComponent(key: .label), frame = textFrame
        label.contents = NSImage(size: frame.size, flipped: false) { [self] _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.translateBy(x: -frame.minX, y: 0)
            drawText(in: context, color: .labelColor)
            return true
        }
        label.frame = frame
        return [image, label]
    }
}
