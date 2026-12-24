import WebKit
import XCTest
@testable import QuickFiles
@testable import QuickFilesCore

@MainActor
final class PreviewWebPaneTests: XCTestCase {
    private var root: URL!
    private var window: NSWindow!
    private var pane: PreviewWebPane!
    private var frozen: [pid_t] = []

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PreviewWebPaneTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        pane = PreviewWebPane(timeLimit: 20)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = pane
        window.orderFront(nil)
    }

    override func tearDown() async throws {
        frozen.forEach { kill($0, SIGKILL) }
        window.close()
        try FileManager.default.removeItem(at: root)
    }

    private func page(_ name: String) throws -> URL {
        let url = root.appendingPathComponent("\(name).html")
        try Data("<title>\(name)</title><h1>\(name)</h1>".utf8).write(to: url)
        return url
    }

    private func wait(_ what: String, line: UInt = #line, until condition: () -> Bool) async throws {
        let deadline = Date(timeIntervalSinceNow: 30)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("Timed out waiting for \(what)", line: line)
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func showAndWait(_ name: String, line: UInt = #line) async throws {
        pane.show(try page(name), as: .html)
        XCTAssertNotNil(pane.message, "The page before \(name) is still visible", line: line)
        try await wait("\(name) to appear", line: line) { pane.message == nil }
        XCTAssertEqual(pane.webView?.title, name, line: line)
    }

    /// Makes the page's process stop answering, as happens when WebKit's own helpers hang.
    private func freeze() throws {
        let process = try XCTUnwrap(pane.webView?.value(forKey: "_webProcessIdentifier") as? pid_t)
        XCTAssertEqual(kill(process, SIGSTOP), 0)
        frozen.append(process)
    }

    func testPagesStayCoveredUntilTheyAppear() async throws {
        try await showAndWait("a")
        try await showAndWait("b")
        try await showAndWait("a")
    }

    func testReloadingTheSameFileKeepsItVisible() async throws {
        try await showAndWait("a")
        pane.show(root.appendingPathComponent("a.html"), as: .html)
        XCTAssertNil(pane.message)
    }

    func testStalledPageIsLoadedAgain() async throws {
        pane = PreviewWebPane(timeLimit: 5)
        window.contentView = pane
        try await showAndWait("a")
        try freeze()
        try await showAndWait("b")
    }

    func testPageThatNeverLoadsShowsAMessageAndTheNextOneLoads() async throws {
        final class StuckWebView: PreviewWebView {
            override func show(_ file: URL, as format: PreviewFormat) {}
        }
        var isStuck = true
        pane = PreviewWebPane(timeLimit: 2) { isStuck ? StuckWebView() : PreviewWebView() }
        window.contentView = pane
        pane.show(try page("a"), as: .html)
        try await wait("the message") { pane.message == PreviewWebPane.failure }
        isStuck = false
        try await showAndWait("b")
    }

    func testNextPageDoesNotWaitForAStalledOne() async throws {
        try await showAndWait("a")
        try freeze()
        pane.show(try page("b"), as: .html)
        try await Task.sleep(nanoseconds: 1_200_000_000)
        XCTAssertEqual(pane.message, "正在加载…")
        try await showAndWait("c")
    }

    func testClearingDropsAStalledPage() async throws {
        try await showAndWait("a")
        try freeze()
        pane.show(try page("b"), as: .html)
        pane.clear()
        try await showAndWait("c")
    }

    func testQuitProcessAndMissingFileShowAMessage() async throws {
        try await showAndWait("a")
        try freeze()
        kill(frozen[0], SIGKILL)
        try await wait("the message") { pane.message == PreviewWebPane.failure }
        pane.show(root.appendingPathComponent("missing.html"), as: .html)
        XCTAssertNotEqual(pane.message, PreviewWebPane.failure)
        try await wait("the message") { pane.message == PreviewWebPane.failure }
        try await showAndWait("b")
    }
}
