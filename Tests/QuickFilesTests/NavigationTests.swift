import AppKit
import XCTest
@testable import QuickFiles
@testable import QuickFilesCore

final class NavigationTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        for name in ["first", "second"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try Data().write(to: root.appendingPathComponent("file.txt"))
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    func testEditingPathAgainKeepsFieldOpen() throws {
        let bar = PathBarView(frame: NSRect(x: 0, y: 0, width: 600, height: 34))
        let window = NSWindow(contentRect: bar.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = bar
        bar.update(folder: root, isFavorite: false)
        let field = try XCTUnwrap(bar.subviews.first { $0.accessibilityLabel() == "路径" } as? NSTextField)

        for _ in 1...3 {
            bar.edit()
            XCTAssertFalse(field.isHidden)
            XCTAssertNotNil(field.currentEditor())
            XCTAssertEqual(field.currentEditor()?.selectedRange.length, (root.path as NSString).length)
        }
    }

    func testGoingBackRestoresSelection() {
        let pane = PaneViewController(session: .init(tabs: [root.path], activeTab: 0))
        _ = pane.view
        wait("the folder") { pane.list.items.count == 3 }
        pane.reload(selecting: [root.appendingPathComponent("file.txt")])
        wait("the selection") { pane.selectedItems.map(\.name) == ["file.txt"] }

        pane.navigate(to: root.appendingPathComponent("second"))
        wait("the second folder") { pane.list.folder.lastPathComponent == "second" && !pane.list.isLoading }
        pane.goBack()
        wait("the restored selection") { pane.selectedItems.map(\.name) == ["file.txt"] }

        // Leaving again before anything has loaded must not forget it.
        pane.goForward()
        pane.goBack()
        pane.goForward()
        pane.goBack()
        wait("the selection after going back and forth") { pane.selectedItems.map(\.name) == ["file.txt"] }
    }

    private func wait(_ what: String, until condition: @escaping () -> Bool) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        expectation.expectationDescription = what
        wait(for: [expectation], timeout: 5)
    }
}
