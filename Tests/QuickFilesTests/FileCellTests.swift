import AppKit
import XCTest
@testable import QuickFiles
@testable import QuickFilesCore

final class FileCellTests: XCTestCase {
    private var root: URL!
    private var window: NSWindow!
    private let list = FileListViewController()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for name in ["a.txt", "b.txt"] { try Data(name.utf8).write(to: root.appendingPathComponent(name)) }
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = list
        window.setContentSize(NSSize(width: 700, height: 300))
        let items = DirectoryLister.sorted(try DirectoryLister.items(in: root, showHidden: false), by: SortOrder())
        list.show(items, sortedBy: SortOrder(), in: root, selection: ["a.txt"])
        window.layoutIfNeeded()
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func cell(_ column: String, _ row: Int) throws -> FileCell {
        let index = list.table.column(withIdentifier: .init(column))
        return try XCTUnwrap(list.table.view(atColumn: index, row: row, makeIfNecessary: true) as? FileCell)
    }

    func testCellsAreReadableByVoiceOver() throws {
        for (column, text) in [("name", "a.txt"), ("size", "5 "), ("kind", list.items[0].kind)] {
            let cell = try cell(column, 0)
            XCTAssertTrue(cell.isAccessibilityElement())
            XCTAssertTrue(try XCTUnwrap(cell.accessibilityValue() as? String).hasPrefix(text), column)
        }
    }

    func testRenameSendsTheNewNameAndRemovesTheField() throws {
        var renamed: [String] = []
        list.onRename = { item, name, _ in renamed.append("\(item.name) -> \(name)") }
        list.renameSelected()
        let field = try XCTUnwrap(try cell("name", 0).subviews.first as? NSTextField)
        let editor = try XCTUnwrap(field.currentEditor())
        XCTAssertEqual(editor.selectedRange, NSRange(location: 0, length: 1))
        editor.string = "c.txt"
        window.makeFirstResponder(list.table)
        XCTAssertEqual(renamed, ["a.txt -> c.txt"])
        XCTAssertFalse(list.isRenaming)
        let nameCell = try cell("name", 0)
        let removed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in nameCell.subviews.isEmpty }, object: nil)
        wait(for: [removed], timeout: 5)
        XCTAssertEqual(try cell("name", 0).text, "a.txt")
    }

    func testDraggingShowsIconAndName() throws {
        XCTAssertEqual(try cell("name", 0).draggingImageComponents.map(\.key), [.icon, .label])
        XCTAssertTrue(try cell("size", 0).draggingImageComponents.isEmpty)
    }
}
