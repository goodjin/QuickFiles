import AppKit
import XCTest
@testable import QuickFiles

final class TabBarTests: XCTestCase {
    func testManyTabsStayReadableWithoutWideningTheBar() throws {
        let bar = TabBarView(frame: .zero)
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 34))
        bar.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(bar)
        let width = bar.widthAnchor.constraint(equalToConstant: 500)
        width.priority = .init(250)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: host.leadingAnchor), bar.topAnchor.constraint(equalTo: host.topAnchor), width,
        ])
        let scroll = try XCTUnwrap(bar.subviews.compactMap { $0 as? NSScrollView }.first)
        let stack = try XCTUnwrap(scroll.documentView as? NSStackView)
        func show(_ count: Int, selected: Int) {
            bar.update(folders: (0..<count).map { URL(fileURLWithPath: "/tmp/folder \($0)") }, selected: selected)
            host.layoutSubtreeIfNeeded()
        }

        show(3, selected: 0)
        XCTAssertEqual(stack.frame.width, scroll.contentView.bounds.width, accuracy: 1, "a few tabs fill the bar")

        show(35, selected: 34)
        XCTAssertEqual(bar.frame.width, 500, accuracy: 1)
        XCTAssertTrue(stack.arrangedSubviews.allSatisfy { $0.frame.width >= TabBarView.minTabWidth - 1 })
        XCTAssertTrue(scroll.documentVisibleRect.insetBy(dx: -1, dy: -1).contains(stack.arrangedSubviews[34].frame))

        show(35, selected: 0)
        XCTAssertTrue(scroll.documentVisibleRect.insetBy(dx: -1, dy: -1).contains(stack.arrangedSubviews[0].frame))
    }

    func testHeldFilesFollowTheTabUnderAStillPointer() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folders = (0..<20).map { root.appendingPathComponent("folder \($0)") }
        for folder in folders { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let file = root.appendingPathComponent("file.txt")
        try Data("x".utf8).write(to: file)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 34), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let bar = TabBarView(frame: window.contentLayoutRect)
        window.contentView = bar
        bar.update(folders: folders, selected: 0)
        bar.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(bar.subviews.compactMap { $0 as? TabScrollView }.first)
        let stack = try XCTUnwrap(scroll.documentView as? NSStackView)
        let drag = Drag(file)
        defer {
            drag.draggingPasteboard.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        scroll.dragLocation = { drag.draggingLocation }
        var opened: [Int] = []
        var dropped: URL?
        bar.onSelect = { opened.append($0) }
        bar.onDrop = { _, folder, _ in dropped = folder }
        func move(to x: CGFloat) { drag.draggingLocation = scroll.convert(NSPoint(x: x, y: scroll.bounds.midY), to: nil) }
        func wait(_ seconds: TimeInterval, until done: () -> Bool = { false }) {
            let end = Date(timeIntervalSinceNow: seconds)
            while !done(), Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        }

        // One update only: a pointer held still gets few.
        move(to: scroll.bounds.maxX - 10)
        _ = scroll.draggingEntered(drag)
        wait(20) { scroll.documentVisibleRect.maxX >= stack.frame.width - 1 }
        XCTAssertEqual(scroll.documentVisibleRect.maxX, stack.frame.width, accuracy: 1)
        XCTAssertEqual(opened, [], "tabs passing under the pointer stay closed")
        XCTAssertEqual(stack.arrangedSubviews.compactMap { $0 as? TabItemView }.filter(\.isDropTarget).map(\.folder), [folders[19]])

        wait(3) { !opened.isEmpty }
        XCTAssertEqual(opened, [19], "resting on the last tab opens it")
        XCTAssertTrue(scroll.performDragOperation(drag))
        wait(2) { dropped != nil }
        XCTAssertEqual(dropped, folders[19])

        let end = scroll.documentVisibleRect.minX
        move(to: scroll.bounds.midX)
        _ = scroll.draggingEntered(drag)
        wait(0.3)
        XCTAssertEqual(scroll.documentVisibleRect.minX, end, "the middle doesn't scroll")
        scroll.draggingExited(drag)
        move(to: 10)
        wait(0.3)
        XCTAssertEqual(scroll.documentVisibleRect.minX, end, "nothing scrolls after the drag leaves")
    }
}
