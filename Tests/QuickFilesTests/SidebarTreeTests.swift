import AppKit
import XCTest
@testable import QuickFiles
@testable import QuickFilesCore

final class SidebarTreeTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        AppDelegate.folders.removeFavorite(root)
        try FileManager.default.removeItem(at: root)
    }

    func testExpandingFavoriteShowsSubfoldersOnly() throws {
        try makeFolder("alpha")
        try makeFolder("beta")
        try makeFolder(".secret")
        try makeFolder("Demo.app")
        try Data("x".utf8).write(to: root.appendingPathComponent("note.txt"))

        let (sidebar, outline, item) = try sidebarWithRootFavorite()
        outline.expandItem(item)
        wait("subfolders loaded") { outline.numberOfChildren(ofItem: item) == 2 }
        XCTAssertEqual(childNames(of: item, in: outline, sidebar: sidebar), ["alpha", "beta"])
    }

    func testShowHiddenIncludesHiddenSubfolders() throws {
        try makeFolder("alpha")
        try makeFolder(".secret")

        let (sidebar, outline, item) = try sidebarWithRootFavorite()
        outline.expandItem(item)
        wait("visible subfolders loaded") { outline.numberOfChildren(ofItem: item) == 1 }

        sidebar.showHidden = true
        wait("hidden subfolders loaded") { outline.numberOfChildren(ofItem: item) == 2 }
        XCTAssertEqual(childNames(of: item, in: outline, sidebar: sidebar), [".secret", "alpha"])
    }

    func testDropOnNestedSubfolderMovesFilesIntoIt() throws {
        let child = try makeFolder("nested")
        let file = root.appendingPathComponent("file.txt")
        try Data("x".utf8).write(to: file)

        let (sidebar, outline, item) = try sidebarWithRootFavorite()
        outline.expandItem(item)
        wait("nested folder loaded") { outline.numberOfChildren(ofItem: item) == 1 }
        let childItem = try XCTUnwrap(outline.child(0, ofItem: item))

        var dropped: (sources: [URL], target: URL, kind: TransferKind)?
        sidebar.onDrop = { dropped = ($0, $1, $2) }

        let drag = Drag(file)
        defer { drag.draggingPasteboard.releaseGlobally() }
        XCTAssertEqual(sidebar.outlineView(outline, validateDrop: drag, proposedItem: childItem, proposedChildIndex: NSOutlineViewDropOnItemIndex), .move)
        XCTAssertTrue(sidebar.outlineView(outline, acceptDrop: drag, item: childItem, childIndex: NSOutlineViewDropOnItemIndex))
        wait("the drop") { dropped != nil }
        XCTAssertEqual(dropped?.sources.map(\.lastPathComponent), ["file.txt"])
        XCTAssertEqual(dropped?.target.path, child.path)
        XCTAssertEqual(dropped?.kind, .move)
    }

    func testHighlightSelectsExpandedSubfolder() throws {
        let child = try makeFolder("nested")
        let (sidebar, outline, item) = try sidebarWithRootFavorite()
        outline.expandItem(item)
        wait("nested folder loaded") { outline.numberOfChildren(ofItem: item) == 1 }
        let childItem = try XCTUnwrap(outline.child(0, ofItem: item))

        sidebar.highlight(child)
        XCTAssertEqual(outline.selectedRow, outline.row(forItem: childItem))
    }

    func testRefreshExpandedUpdatesSubfolders() throws {
        try makeFolder("alpha")
        let (sidebar, outline, item) = try sidebarWithRootFavorite()
        outline.expandItem(item)
        wait("initial subfolder loaded") { outline.numberOfChildren(ofItem: item) == 1 }

        try makeFolder("gamma")
        sidebar.refreshExpanded()
        wait("refreshed subfolders loaded") { outline.numberOfChildren(ofItem: item) == 2 }
        XCTAssertEqual(childNames(of: item, in: outline, sidebar: sidebar), ["alpha", "gamma"])
    }

    // MARK: Helpers

    @discardableResult
    private func makeFolder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func sidebarWithRootFavorite() throws -> (SidebarViewController, NSOutlineView, Any) {
        AppDelegate.folders.addFavorite(root)
        let sidebar = SidebarViewController()
        let outline = try XCTUnwrap((sidebar.view as? NSScrollView)?.documentView as? NSOutlineView)
        let row = try XCTUnwrap(AppDelegate.folders.favorites.firstIndex { $0.path == root.path }) + 1
        let item = try XCTUnwrap(outline.item(atRow: row))
        return (sidebar, outline, item)
    }

    private func childNames(of item: Any, in outline: NSOutlineView, sidebar: SidebarViewController) -> [String] {
        (0..<outline.numberOfChildren(ofItem: item)).compactMap { index in
            guard let child = outline.child(index, ofItem: item),
                  let cell = sidebar.outlineView(outline, viewFor: outline.tableColumns.first, item: child) as? NSTableCellView else {
                return nil
            }
            return cell.textField?.stringValue
        }
    }

    private func wait(_ what: String, until condition: @escaping () -> Bool) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        expectation.expectationDescription = what
        wait(for: [expectation], timeout: 5)
    }
}
