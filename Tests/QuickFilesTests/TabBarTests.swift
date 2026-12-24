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
}
