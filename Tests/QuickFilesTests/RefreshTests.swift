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
