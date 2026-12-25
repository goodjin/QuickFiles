import AppKit
import XCTest
@testable import QuickFiles
@testable import QuickFilesCore

final class RefreshTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    func testSortingDuringRenameAppliesToRefreshedFiles() throws {
        let list = FileListViewController()
        let window = NSWindow(contentViewController: list)
        window.setContentSize(NSSize(width: 600, height: 300))
        try write(10, to: "a.txt")
        try write(3000, to: "b.txt")
        list.show(try items(), sortedBy: SortOrder(), in: root, selection: ["a.txt"])
        list.renameSelected()
        XCTAssertTrue(list.isRenaming)

        try write(1500, to: "c.txt")
        list.show(try items(), sortedBy: SortOrder(), in: root, selection: nil)
        XCTAssertEqual(list.items.map(\.name), ["a.txt", "b.txt"])
        list.table.sortDescriptors = [NSSortDescriptor(key: "size", ascending: false)]

        wait("the new file") { list.items.count == 3 }
        XCTAssertEqual(list.items.map(\.name), ["b.txt", "c.txt", "a.txt"])
    }

    func testLeavingTabBeforeItLoadsKeepsWhatToSelect() throws {
        for name in ["first", "second/inner", "third"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let pane = PaneViewController(session: .init(tabs: ["first", "third"].map { root.appendingPathComponent($0).path }, activeTab: 0))
        _ = pane.view
        wait("the first folder") { pane.list.folder.lastPathComponent == "first" && !pane.list.isLoading }
        pane.navigate(to: root.appendingPathComponent("second"), selecting: ["inner"])
        pane.selectTab(1)
        pane.selectTab(0)
        wait("the selection") { pane.selectedItems.map(\.name) == ["inner"] }
    }

    func testRefreshHeldBackByRenameStaysOutOfNextFolder() throws {
        let list = FileListViewController()
        let window = NSWindow(contentViewController: list)
        window.setContentSize(NSSize(width: 600, height: 300))
        try write(10, to: "a.txt")
        list.show(try items(), sortedBy: SortOrder(), in: root, selection: ["a.txt"])
        list.renameSelected()
        XCTAssertTrue(list.isRenaming)
        list.show(try items(), sortedBy: SortOrder(), in: root, selection: nil)

        list.show(.loading, in: root.appendingPathComponent("next"))
        let queued = expectation(description: "work queued by the end of the rename")
        DispatchQueue.main.async { queued.fulfill() }
        wait(for: [queued], timeout: 5)
        XCTAssertTrue(list.isLoading)
        XCTAssertTrue(list.items.isEmpty)
    }

    func testArrowKeysStartAtTopOfNextFolder() throws {
        let list = FileListViewController()
        let window = NSWindow(contentViewController: list)
        window.setContentSize(NSSize(width: 600, height: 300))
        for name in ["a", "b", "c", "d"] { try write(1, to: name) }
        let files = try items()
        list.show(files, sortedBy: SortOrder(), in: root, selection: ["c"])
        list.show(files.filter { $0.name != "c" }, sortedBy: SortOrder(), in: root, selection: nil)

        let next = root.appendingPathComponent("next")
        list.show(.loading, in: next)
        list.show(files, sortedBy: SortOrder(), in: next, selection: [])
        let down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        list.table.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: down, charactersIgnoringModifiers: down, isARepeat: false, keyCode: 125
        )))
        XCTAssertEqual(list.selectedItems.map(\.name), ["a"])
    }

    func testNeverShowsPreviousFolderUnderNewTitle() throws {
        for name in ["first/a", "second/b"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let first = root.appendingPathComponent("first"), second = root.appendingPathComponent("second")
        let pane = PaneViewController(session: .init(tabs: [first.path, second.path], activeTab: 0))
        _ = pane.view
        wait("the first folder") { pane.list.items.map(\.name) == ["a"] }
        pane.list.table.selectAll(nil)

        let steps: [(String, URL, String, () -> Void)] = [
            ("opening", second, "b", { pane.navigate(to: second) }),
            ("going back", first, "a", { pane.goBack() }),
            ("going forward", second, "b", { pane.goForward() }),
            ("going back again", first, "a", { pane.goBack() }),
            ("switching tab", second, "b", { pane.selectTab(1) }),
            ("closing tab", first, "a", { pane.closeActiveTab() }),
        ]
        for (step, folder, file, go) in steps {
            go()
            // The main queue has not run since, so this is what the user sees until the folder has been read.
            XCTAssertEqual(pane.folder.path, folder.path, step)
            XCTAssertEqual(pane.list.folder.path, folder.path, step)
            XCTAssertEqual(pane.list.table.numberOfRows, 0, step)
            XCTAssertTrue(pane.selectedItems.isEmpty, step)
            wait(step) { pane.list.items.map(\.name) == [file] }
        }
    }

    private func items() throws -> [FileItem] {
        DirectoryLister.sorted(try DirectoryLister.items(in: root, showHidden: false), by: SortOrder())
    }

    private func write(_ size: Int, to name: String) throws {
        try Data(count: size).write(to: root.appendingPathComponent(name))
    }

    private func wait(_ what: String, until condition: @escaping () -> Bool) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        expectation.expectationDescription = what
        wait(for: [expectation], timeout: 5)
    }
}
