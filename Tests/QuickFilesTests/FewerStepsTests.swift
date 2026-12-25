import AppKit
import XCTest
@testable import QuickFiles
@testable import QuickFilesCore

final class FewerStepsTests: XCTestCase {
    private var root: URL!
    private var window: NSWindow!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
    }

    override func tearDownWithError() throws {
        window.close()
        try FileManager.default.removeItem(at: root)
    }

    func testTabRenamesOneFileAfterAnother() throws {
        let pane = try pane(with: ["a.txt", "b.txt", "c.txt"])
        pane.reload(selecting: [root.appendingPathComponent("a.txt")]) { $0.renameSelected() }
        // The new name sorts last, so the next file is not simply the next row.
        try type("z", then: #selector(NSResponder.insertTab(_:)), in: pane, over: "a.txt")
        // Leaving a name as it is moves on too.
        try type(nil, then: #selector(NSResponder.insertTab(_:)), in: pane, over: "b.txt")
        try type("y", then: #selector(NSResponder.insertNewline(_:)), in: pane, over: "c.txt")
        wait("the new names") { pane.list.items.map(\.name) == ["b.txt", "y.txt", "z.txt"] && !pane.list.isRenaming }
    }

    func testNewFileTakesTypedExtension() throws {
        let pane = try pane(with: ["other.txt", "未命名.txt"])
        pane.reload(selecting: [root.appendingPathComponent("未命名.txt")]) { $0.renameSelected(isNew: true) }
        try type("notes.md", then: #selector(NSResponder.insertTab(_:)), in: pane, over: "未命名.txt")
        wait("the new name") { pane.selectedItems.map(\.name) == ["notes.md"] && !pane.list.isRenaming }
    }

    func testNewFileKeepsExtensionTypedInFull() throws {
        for text in ["report.md.txt", "r"] {
            let name = "未命名.txt"
            let pane = try pane(with: [name])
            pane.reload(selecting: [root.appendingPathComponent(name)]) { $0.renameSelected(isNew: true) }
            wait("the name being edited") { pane.list.isRenaming }
            let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
            if text == "r" { editor.insertText("eport.md.txt", replacementRange: editor.selectedRange()) }
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            wait("the new name") { pane.selectedItems.map(\.name) == ["report.md.txt"] && !pane.list.isRenaming }
            try FileManager.default.removeItem(at: root.appendingPathComponent("report.md.txt"))
        }
    }

    func testUndoingAnEditOfTheExtensionForgetsIt() throws {
        let name = "未命名.txt"
        let pane = try pane(with: [name])
        pane.reload(selecting: [root.appendingPathComponent(name)]) { $0.renameSelected(isNew: true) }
        wait("the name being edited") { pane.list.isRenaming }
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        let stem = editor.selectedRange()
        editor.setSelectedRange(NSRange(location: stem.length, length: 4))
        editor.deleteBackward(nil)
        XCTAssertEqual(editor.string, "未命名")
        editor.undoManager?.undo()
        XCTAssertEqual(editor.string, name)

        editor.setSelectedRange(stem)
        editor.insertText("notes.md", replacementRange: stem)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        wait("the new name") { pane.selectedItems.map(\.name) == ["notes.md"] && !pane.list.isRenaming }
    }

    func testDropOnSidebarFolderMovesFilesIntoIt() throws {
        let file = root.appendingPathComponent("file.txt"), target = root.appendingPathComponent("target", isDirectory: true)
        try Data("x".utf8).write(to: file)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        AppDelegate.folders.addFavorite(target)
        defer { AppDelegate.folders.removeFavorite(target) }
        let sidebar = SidebarViewController()
        let outline = try XCTUnwrap((sidebar.view as? NSScrollView)?.documentView as? NSOutlineView)
        let row = try XCTUnwrap(AppDelegate.folders.favorites.firstIndex { $0.path == target.path }) + 1
        let item = try XCTUnwrap(outline.item(atRow: row))
        var dropped: (sources: [URL], target: URL, kind: TransferKind)?
        sidebar.onDrop = { dropped = ($0, $1, $2) }

        let drag = Drag(file)
        defer { drag.draggingPasteboard.releaseGlobally() }
        XCTAssertEqual(sidebar.outlineView(outline, validateDrop: drag, proposedItem: item, proposedChildIndex: 0), [])
        XCTAssertFalse(sidebar.outlineView(outline, acceptDrop: drag, item: item, childIndex: NSOutlineViewDropOnItemIndex))
        XCTAssertEqual(sidebar.outlineView(outline, validateDrop: drag, proposedItem: item, proposedChildIndex: NSOutlineViewDropOnItemIndex), .move)
        XCTAssertTrue(sidebar.outlineView(outline, acceptDrop: drag, item: item, childIndex: NSOutlineViewDropOnItemIndex))
        wait("the drop") { dropped != nil }
        XCTAssertEqual(dropped?.sources.map(\.lastPathComponent), ["file.txt"])
        XCTAssertEqual(dropped?.target.path, target.path)
        XCTAssertEqual(dropped?.kind, .move)
    }

    func testDownAndReturnGoToPreviousFolder() throws {
        let folders = ["earlier", "previous", "current"].map { root.appendingPathComponent($0, isDirectory: true) }
        for folder in folders {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            AppDelegate.folders.noteVisit(folder)
        }
        let bar = PathBarView(frame: NSRect(x: 0, y: 0, width: 600, height: 34))
        window.contentView = bar
        bar.update(folder: folders[2], isFavorite: false)
        var went: [PathJump.Destination] = []
        bar.onGo = { went.append($0) }
        let field = try XCTUnwrap(bar.subviews.first { $0.accessibilityLabel() == "路径" } as? NSTextField)
        func press(_ keys: Selector...) {
            keys.forEach { _ = bar.control(field, textView: NSTextView(), doCommandBy: $0) }
        }

        bar.edit()
        press(#selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertNewline(_:)))
        bar.edit()
        press(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(went.map(path), [folders[1].path, folders[2].path])
    }

    // MARK: Helpers

    private func path(_ destination: PathJump.Destination) -> String {
        switch destination { case .folder(let url), .file(let url): return url.path }
    }

    private func pane(with files: [String]) throws -> PaneViewController {
        for name in files { try Data().write(to: root.appendingPathComponent(name)) }
        let pane = PaneViewController(session: .init(tabs: [root.path], activeTab: 0))
        window.contentViewController = pane
        window.setContentSize(NSSize(width: 700, height: 400))
        wait("the folder") { pane.list.items.count == files.count }
        return pane
    }

    /// Types over the selected part of the name being edited, then presses a key.
    private func type(_ text: String?, then key: Selector, in pane: PaneViewController, over name: String) throws {
        wait("\(name) being renamed") { pane.list.isRenaming && pane.selectedItems.map(\.name) == [name] }
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        XCTAssertEqual(editor.string, name)
        if let text { editor.insertText(text, replacementRange: editor.selectedRange()) }
        editor.doCommand(by: key)
    }

    private func wait(_ what: String, until condition: @escaping () -> Bool) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        expectation.expectationDescription = what
        wait(for: [expectation], timeout: 5)
    }
}
