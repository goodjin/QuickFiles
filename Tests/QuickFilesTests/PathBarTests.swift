import AppKit
import XCTest
@testable import QuickFiles

final class PathBarTests: XCTestCase {
    func testWholeRoundedBackgroundOpensPathEntry() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 40), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let bar = PathBarView(frame: window.contentLayoutRect)
        window.contentView = bar
        bar.update(folder: URL(fileURLWithPath: "/Applications"), isFavorite: false)
        bar.layoutSubtreeIfNeeded()
        let field = try XCTUnwrap(bar.subviews.compactMap { $0 as? NSTextField }.first)
        let segments = try XCTUnwrap(bar.subviews.first { $0 is NSPathControl })

        try click(x: 2, in: bar, window)
        XCTAssertTrue(field.isHidden, "outside the background")
        try click(x: segments.frame.minX - 3, in: bar, window)
        XCTAssertFalse(field.isHidden, "between the background's edge and the segments")
    }

    private func click(x: CGFloat, in bar: PathBarView, _ window: NSWindow) throws {
        let point = NSPoint(x: x, y: bar.bounds.midY)
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: bar.convert(point, to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        try XCTUnwrap(bar.hitTest(bar.superview?.convert(point, from: bar) ?? point)).mouseDown(with: event)
    }
}
