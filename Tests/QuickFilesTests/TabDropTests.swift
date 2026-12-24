import AppKit
import XCTest
@testable import QuickFiles
@testable import QuickFilesCore

final class TabDropTests: XCTestCase {
    private var root: URL!
    private var pane: PaneViewController!
    private var drag: Drag!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        for name in ["first/inner", "second/inner", "source"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let file = root.appendingPathComponent("source/file.txt")
        try Data("x".utf8).write(to: file)
        drag = Drag(file)
        pane = PaneViewController(session: .init(tabs: ["first", "second"].map { root.appendingPathComponent($0).path }, activeTab: 0))
        _ = pane.view
        waitForListing("first")
    }

    override func tearDownWithError() throws {
        pane = nil
        drag.draggingPasteboard.releaseGlobally()
        try FileManager.default.removeItem(at: root)
    }

    func testListTakesNoDropUntilOpenedTabIsShown() {
        XCTAssertEqual(validate(row: -1), .move)
        pane.selectTab(1)
        XCTAssertEqual(validate(row: -1), [])
        XCTAssertEqual(validate(row: 0), [])
        XCTAssertFalse(accept(row: -1))

        waitForListing("second")
        XCTAssertEqual(validate(row: -1), .move)
        XCTAssertEqual(validate(row: 0), .move)
    }

    func testRefusesDropValidatedForPreviousTab() {
        XCTAssertEqual(validate(row: 0), .move)
        pane.selectTab(1)
        XCTAssertFalse(accept(row: 0))
        waitForListing("second")
        XCTAssertFalse(accept(row: 0))
    }

    private func validate(row: Int) -> NSDragOperation {
        pane.list.tableView(pane.list.table, validateDrop: drag, proposedRow: row, proposedDropOperation: .on)
    }

    private func accept(row: Int) -> Bool {
        pane.list.tableView(pane.list.table, acceptDrop: drag, row: row, dropOperation: .on)
    }

    private func waitForListing(_ name: String) {
        let shown = NSPredicate { [pane] _, _ in pane!.list.folder.lastPathComponent == name && pane!.list.items.count == 1 }
        wait(for: [XCTNSPredicateExpectation(predicate: shown, object: nil)], timeout: 5)
    }
}

private final class Drag: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard.withUniqueName()
    let draggingSourceOperationMask: NSDragOperation = [.copy, .move]
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    init(_ file: URL) {
        super.init()
        draggingPasteboard.clearContents()
        draggingPasteboard.writeObjects([file as NSURL])
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
}
