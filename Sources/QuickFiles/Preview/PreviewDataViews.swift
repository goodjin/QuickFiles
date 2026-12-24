import AppKit
import QuickFilesCore

/// Source text. Only the visible part is laid out, so long files open at once.
final class PreviewTextView: NSScrollView {
    private let textView = NSTextView(usingTextLayoutManager: false)

    override init(frame: NSRect) {
        super.init(frame: frame)
        textView.isEditable = false
        textView.isRichText = false
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textColor = .textColor
        textView.textContainerInset = NSSize(width: 11, height: 8)
        textView.layoutManager?.allowsNonContiguousLayout = true
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.setAccessibilityLabel("源码")
        documentView = textView
        hasVerticalScroller = true
        autohidesScrollers = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ text: String, keepsPosition: Bool) {
        let position = textView.visibleRect.origin
        textView.frame.size.width = contentSize.width
        textView.string = text
        textView.scroll(keepsPosition ? position : .zero)
    }

    func clear() { if !textView.string.isEmpty { textView.string = "" } }
}

/// One line of text in the middle of its row.
private final class DetailCell: NSTableCellView {
    let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        label.lineBreakMode = .byTruncatingTail
        label.cell?.truncatesLastVisibleLine = true
        label.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// One line of at most a few hundred characters, which is all a row can show.
private func singleLine(_ text: String) -> String {
    let start = text.prefix(300)
    return start.contains(where: \.isNewline) ? start.split(whereSeparator: \.isNewline).joined(separator: " ⏎ ") : String(start)
}

private func reuse<View: NSView>(_ identifier: String, in table: NSTableView, _ make: () -> View) -> View {
    let identifier = NSUserInterfaceItemIdentifier(identifier)
    if let view = table.makeView(withIdentifier: identifier, owner: nil) as? View { return view }
    let view = make()
    view.identifier = identifier
    return view
}

/// Frees large contents off the main thread, where it would delay the next preview.
private func freeLater<Contents>(_ contents: Contents) {
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) { withExtendedLifetime(contents) {} }
}

private func write(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    NotificationCenter.default.post(name: FileClipboard.didChange, object: nil)
}

/// A CSV file as a table.
final class PreviewTableView: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    private final class Table: NSTableView {
        var onCopy: () -> Void = {}
        @objc func copy(_ sender: Any?) { onCopy() }
    }

    private let table = Table()
    private var content: DelimitedText?

    override init(frame: NSRect) {
        super.init(frame: frame)
        table.style = .inset
        table.rowHeight = 26
        table.intercellSpacing = NSSize(width: 12, height: 0)
        table.headerView = QuietHeaderView(frame: table.headerView?.frame ?? .zero)
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("表格")
        table.onCopy = { [weak self] in self?.copySelection() }
        documentView = table
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ newContent: DelimitedText, keepsPosition: Bool) {
        let position = table.visibleRect.origin
        clear()
        table.tableColumns.forEach(table.removeTableColumn)
        for index in 0..<min(newContent.columnCount, FilePreview.maxTableColumns) {
            let column = NSTableColumn(identifier: .init("\(index)"))
            column.headerCell = QuietHeaderCell()
            column.title = newContent.header.indices.contains(index) ? singleLine(newContent.header[index]) : ""
            column.minWidth = 40
            column.width = Self.width(of: index, in: newContent)
            table.addTableColumn(column)
        }
        content = newContent
        table.reloadData()
        // The header covers the top of the table, so row 0 sits below the origin.
        table.scroll(keepsPosition && position.y > 0 ? position : NSPoint(x: 0, y: -(table.headerView?.frame.height ?? 0)))
    }

    func clear() {
        guard let old = content else { return }
        content = nil
        defer { freeLater(old) }
        table.reloadData()
    }

    /// Fits a column to its first rows.
    private static func width(of column: Int, in content: DelimitedText) -> CGFloat {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        let widest = ([content.header] + content.rows.prefix(30)).reduce(0) { width, row in
            guard row.indices.contains(column) else { return width }
            return max(width, (String(singleLine(row[column]).prefix(40)) as NSString).size(withAttributes: [.font: font]).width)
        }
        return min(max(widest + 8, 44), 260)
    }

    private func copySelection() {
        guard let content, !table.selectedRowIndexes.isEmpty else { return }
        write(content.copyText(of: table.selectedRowIndexes))
    }

    func numberOfRows(in tableView: NSTableView) -> Int { content?.rows.count ?? 0 }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let content, let column, let index = Int(column.identifier.rawValue) else { return nil }
        let cell = reuse("cell", in: tableView, DetailCell.init)
        let values = content.rows[row]
        cell.label.stringValue = values.indices.contains(index) ? singleLine(values[index]) : ""
        return cell
    }
}

/// A JSON file as a tree that can be folded.
final class PreviewJSONView: NSScrollView, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private final class Outline: NSOutlineView {
        var onCopy: () -> Void = {}
        @objc func copy(_ sender: Any?) { onCopy() }
    }

    private let outline = Outline()
    private var roots: [JSONNode] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        let column = NSTableColumn(identifier: .init("value"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .inset
        outline.rowHeight = 24
        outline.indentationPerLevel = 14
        outline.dataSource = self
        outline.delegate = self
        outline.setAccessibilityLabel("JSON")
        outline.onCopy = { [weak self] in self?.copySelection() }
        documentView = outline
        hasVerticalScroller = true
        autohidesScrollers = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ nodes: [JSONNode]) {
        replaceRoots(JSONNode.grouped(nodes))
        outline.sizeLastColumnToFit()
        // Open level by level while everything still fits on a few screens.
        var level = roots
        while !level.isEmpty {
            let next = level.flatMap(\.groupedChildren)
            guard level.count == 1 || outline.numberOfRows + next.count <= 100 else { break }
            level.forEach { outline.expandItem($0) }
            level = next
        }
        outline.scroll(.zero)
    }

    func clear() {
        guard !roots.isEmpty else { return }
        replaceRoots([])
    }

    private func replaceRoots(_ nodes: [JSONNode]) {
        let old = roots
        roots = nodes
        outline.reloadData()
        freeLater(old)
    }

    private func copySelection() {
        guard let node = outline.item(atRow: outline.selectedRow) as? JSONNode else { return }
        if case .string(let text) = node.value { write(text) } else { write(describe(node.value).text) }
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? JSONNode)?.groupedChildren.count ?? roots.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? JSONNode)?.groupedChildren[index] ?? roots[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? JSONNode)?.children.isEmpty == false
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? JSONNode else { return nil }
        let cell = reuse("node", in: outlineView, DetailCell.init)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let (text, color) = describe(node.value)
        let line = NSMutableAttributedString()
        if let key = node.key {
            line.append(NSAttributedString(string: singleLine(key), attributes: [.foregroundColor: NSColor.labelColor]))
            line.append(NSAttributedString(string: "  ", attributes: [:]))
        }
        line.append(NSAttributedString(string: singleLine(text), attributes: [.foregroundColor: color]))
        line.addAttributes([.font: font, .paragraphStyle: paragraph], range: NSRange(location: 0, length: line.length))
        cell.label.attributedStringValue = line
        return cell
    }

    private func describe(_ value: JSONNode.Value) -> (text: String, color: NSColor) {
        switch value {
        case .object(let children): return ("{ \(children.count) 项 }", .secondaryLabelColor)
        case .range: return ("", .secondaryLabelColor)
        case .array(let children): return ("[ \(children.count) 项 ]", .secondaryLabelColor)
        case .string(let text): return ("\"\(text)\"", .systemRed)
        case .number(let text): return (text, .systemBlue)
        case .bool(let value): return (value ? "true" : "false", .systemPurple)
        case .null: return ("null", .systemPurple)
        }
    }
}
