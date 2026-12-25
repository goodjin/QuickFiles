import AppKit

/// Shared measurements and colors, all derived from system colors so they follow the appearance and accent color.
enum Look {
    static let margin: CGFloat = 10
    static let controlHeight: CGFloat = 28
    static let radius: CGFloat = 8

    static let well = shade(light: 0.05, dark: 0.07)
    static let hover = shade(light: 0.05, dark: 0.06)
    static let raised = NSColor(name: nil) { $0.isDark ? NSColor(white: 1, alpha: 0.16) : .white }

    private static func shade(light: CGFloat, dark: CGFloat) -> NSColor {
        NSColor(name: nil) { $0.isDark ? NSColor(white: 1, alpha: dark) : NSColor(white: 0, alpha: light) }
    }
}

extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
}

/// A rounded background that redraws itself when the appearance changes.
class FillView: NSView {
    var fill: NSColor = .clear { didSet { needsDisplay = true } }
    var stroke: NSColor? { didSet { needsDisplay = true } }

    init(radius: CGFloat = Look.radius) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = fill.cgColor
        layer?.borderColor = stroke?.cgColor
        layer?.borderWidth = stroke == nil ? 0 : 1.5
    }
}

/// Column titles on the same tinted material as the list, not the strip AppKit draws, which stands out in dark mode.
final class QuietHeaderView: NSTableHeaderView {
    private let background = NSVisualEffectView()

    // Rows scroll underneath the header, so it has to be opaque.
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        background.removeFromSuperview()
        guard let superview else { return }
        background.material = .contentBackground
        background.frame = superview.bounds
        background.autoresizingMask = [.width, .height]
        superview.addSubview(background, positioned: .below, relativeTo: self)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let tableView else { return }
        for (index, column) in tableView.tableColumns.enumerated() where !column.isHidden {
            let frame = headerRect(ofColumn: index)
            if frame.intersects(dirtyRect) { column.headerCell.draw(withFrame: frame, in: self) }
        }
    }
}

/// A column title in small gray text, without the vertical separators of the standard header.
final class QuietHeaderCell: NSTableHeaderCell {
    var sortAscending: Bool?

    override func draw(withFrame frame: NSRect, in view: NSView) {
        let isSorted = sortAscending != nil
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let text = NSAttributedString(string: stringValue, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: isSorted ? .semibold : .regular),
            .foregroundColor: isSorted ? NSColor.labelColor : NSColor.secondaryLabelColor,
            .paragraphStyle: paragraph,
        ])
        let arrow = sortAscending.flatMap {
            NSImage(systemSymbolName: $0 ? "chevron.up" : "chevron.down", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 8, weight: .semibold)
                    .applying(.init(hierarchicalColor: .secondaryLabelColor)))
        }
        let arrowSpace = arrow.map { $0.size.width + 4 } ?? 0
        // Cells keep half the column spacing free on each side, but headers get the whole column.
        let inset = 2 + ((view as? NSTableHeaderView)?.tableView?.intercellSpacing.width ?? 0) / 2
        let size = text.size(), content = frame.insetBy(dx: inset, dy: 0)
        let width = min(size.width, content.width - arrowSpace)
        // Right-aligned titles keep their text on the column's edge and put the arrow on the other side.
        let isRight = alignment == .right
        let x = isRight ? content.maxX - width : content.minX
        text.draw(in: NSRect(x: x, y: frame.midY - size.height / 2, width: width, height: size.height))
        if let arrow {
            let arrowX = isRight ? x - arrowSpace : x + width + 4
            arrow.draw(in: NSRect(x: arrowX, y: frame.midY - arrow.size.height / 2, width: arrow.size.width, height: arrow.size.height),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    override func highlight(_ flag: Bool, withFrame frame: NSRect, in view: NSView) { draw(withFrame: frame, in: view) }
    override func drawSortIndicator(withFrame frame: NSRect, in view: NSView, ascending: Bool, priority: Int) {}
}

extension URL {
    /// Line symbols for the sidebar, in the accent color like Finder's.
    var sidebarSymbol: String {
        let manager = FileManager.default
        let known: [(FileManager.SearchPathDirectory, String)] = [
            (.desktopDirectory, "menubar.dock.rectangle"), (.documentDirectory, "doc"),
            (.downloadsDirectory, "arrow.down.circle"), (.picturesDirectory, "photo"),
            (.musicDirectory, "music.note"), (.moviesDirectory, "film"),
        ]
        if path == manager.homeDirectoryForCurrentUser.path { return "house" }
        if path == "/Applications" { return "square.grid.2x2" }
        return known.first { manager.urls(for: $0.0, in: .userDomainMask).first?.path == path }?.1 ?? "folder"
    }
}
