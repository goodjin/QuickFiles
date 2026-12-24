import AppKit
import QuickFilesCore

/// Colors, fonts and measurements shared by every part of the window.
enum Theme {
    static let background = color(0xFFFFFF, 0x14171C)
    static let stripe = color(0xF5F7F9, 0x191D23)
    static let chrome = color(0xE9EDF1, 0x1E232B)
    static let chromeInactive = color(0xF3F5F7, 0x171B21)
    static let sidebar = color(0xE1E6EB, 0x0F1216)
    static let line = color(0xCBD2DA, 0x2C333D)
    static let text = color(0x1A1F26, 0xDCE1E8)
    static let dim = color(0x586270, 0x8D97A5)
    static let accent = color(0xB04F00, 0xFFB224)
    static let onAccent = color(0xFFFFFF, 0x1A1300)
    static let selection = color(0xF9DFC4, 0x4A3A1A)
    static let idleSelection = color(0xE2E7ED, 0x2A313B)
    static let keycap = color(0xFFFFFF, 0x2F3742)
    static let sizeBar = color(0xDCE4EC, 0x2A3542)

    static let name = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    static let folderName = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
    static let detail = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    static let label = NSFont.systemFont(ofSize: 11)
    static let strongLabel = NSFont.systemFont(ofSize: 11, weight: .semibold)

    static let rowHeight: CGFloat = 20
    static let barHeight: CGFloat = 28
    static let inset: CGFloat = 8
    /// Room for the close, minimize and zoom buttons, which float over the content.
    static let windowButtonsWidth: CGFloat = 78

    private static func color(_ light: Int, _ dark: Int) -> NSColor {
        func rgb(_ hex: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        let lightColor = rgb(light), darkColor = rgb(dark)
        return NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? darkColor : lightColor }
    }

    fileprivate static let categoryStyles: [FileCategory: (image: NSImage, color: NSColor)] = [
        .folder: (symbol("folder.fill"), accent),
        .code: (symbol("chevron.left.forwardslash.chevron.right"), color(0x0B5CB8, 0x6CB6FF)),
        .image: (symbol("photo"), color(0x12734A, 0x63D297)),
        .media: (symbol("play.rectangle.fill"), color(0xB0245F, 0xF284B4)),
        .archive: (symbol("archivebox.fill"), color(0x6440BC, 0xB9A0FF)),
        .document: (symbol("doc.text"), color(0x0A6C78, 0x62CDD4)),
        .app: (symbol("app.fill"), text),
        .other: (symbol("doc"), dim),
    ]

    static func symbol(_ name: String) -> NSImage {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)!
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))!
    }
}

extension FileCategory {
    var image: NSImage { Theme.categoryStyles[self]!.image }
    var color: NSColor { Theme.categoryStyles[self]!.color }
}

/// A plain colored area that follows light and dark mode.
class FillView: NSView {
    var color: NSColor { didSet { needsDisplay = true } }

    init(_ color: NSColor) {
        self.color = color
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        bounds.fill()
    }
}

final class ThemedSplitView: NSSplitView {
    override var dividerColor: NSColor { Theme.line }

    static func make() -> ThemedSplitView {
        let view = ThemedSplitView()
        view.isVertical = true
        view.dividerStyle = .thin
        return view
    }
}

/// Marks the selection with a tint and a bar at the leading edge; the bar shows only where the keyboard is.
final class ThemedRowView: NSTableRowView {
    var isStriped = false { didSet { needsDisplay = true } }

    /// For lists driven from a text field, which never have focus themselves.
    var alwaysEmphasized = false

    static func make(in table: NSTableView, striped: Bool = false) -> ThemedRowView {
        let identifier = NSUserInterfaceItemIdentifier("row")
        let row = table.makeView(withIdentifier: identifier, owner: nil) as? ThemedRowView ?? ThemedRowView()
        row.identifier = identifier
        row.isStriped = striped
        return row
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override func drawBackground(in dirtyRect: NSRect) {
        guard isStriped else { return }
        Theme.stripe.setFill()
        bounds.fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        let isEmphasized = isEmphasized || alwaysEmphasized
        (isEmphasized ? Theme.selection : Theme.idleSelection).setFill()
        bounds.fill()
        guard isEmphasized else { return }
        Theme.accent.setFill()
        NSRect(x: 0, y: 0, width: 3, height: bounds.height).fill()
    }

    override func drawDraggingDestinationFeedback(in dirtyRect: NSRect) {
        Theme.accent.setStroke()
        let outline = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1))
        outline.lineWidth = 2
        outline.stroke()
    }
}

final class ThemedHeaderCell: NSTableHeaderCell {
    override func draw(withFrame frame: NSRect, in view: NSView) {
        Theme.chromeInactive.setFill()
        frame.fill()
        Theme.line.setFill()
        NSRect(x: frame.minX, y: frame.maxY - 1, width: frame.width, height: 1).fill()

        let table = (view as? NSTableHeaderView)?.tableView
        let column = table?.tableColumns.first { $0.headerCell === self }
        let sort = table?.sortDescriptors.first
        let isSorted = sort != nil && sort?.key == column?.sortDescriptorPrototype?.key
        let arrow = isSorted ? (sort!.ascending ? " ↑" : " ↓") : ""
        let text = NSAttributedString(string: stringValue + arrow, attributes: [
            .font: isSorted ? Theme.strongLabel : Theme.label,
            .foregroundColor: isSorted ? Theme.accent : Theme.dim,
        ])
        let size = text.size()
        let isFirst = column === table?.tableColumns.first
        let x = alignment == .right ? frame.maxX - size.width - 6 : frame.minX + (isFirst ? Theme.inset : 5)
        text.draw(at: NSPoint(x: x, y: frame.midY - size.height / 2))
    }

    override func highlight(_ flag: Bool, withFrame frame: NSRect, in view: NSView) { draw(withFrame: frame, in: view) }
}
