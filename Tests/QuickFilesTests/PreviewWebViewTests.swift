import Network
import WebKit
import XCTest
@testable import QuickFiles
@testable import QuickFilesCore

/// Pages can show local files from anywhere, which is only safe while nothing in them runs or reaches the network.
@MainActor
final class PreviewWebViewTests: XCTestCase {
    private var root: URL!
    private var server: NWListener!
    private var connections = 0
    private var address = ""

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PreviewWebViewTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("page"), withIntermediateDirectories: true)
        let ready = expectation(description: "listening")
        server = try NWListener(using: .tcp, on: .any)
        server.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.connections += 1 }
            connection.cancel()
        }
        server.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        server.start(queue: .main)
        await fulfillment(of: [ready], timeout: 10)
        address = "http://127.0.0.1:\(server.port!.rawValue)"
    }

    override func tearDown() async throws {
        server.cancel()
        try FileManager.default.removeItem(at: root)
    }

    private func write(_ name: String, _ text: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data(text.replacingOccurrences(of: "HOST", with: address).utf8).write(to: url)
        return url
    }

    private func settle(_ view: WKWebView) async throws {
        try await Task.sleep(nanoseconds: 300_000_000)
        let deadline = Date(timeIntervalSinceNow: 30)
        while view.isLoading {
            guard Date() < deadline else {
                // XCTest does not reliably name a thrown error, so the failure is recorded here.
                XCTFail("\(view.url?.lastPathComponent ?? "The page") was still loading after 30 seconds")
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        // Leaves time for refreshes, timers and speculative connections.
        try await Task.sleep(nanoseconds: 2_000_000_000)
    }

    private func open(_ url: URL, as format: PreviewFormat) async throws -> PreviewWebView {
        let view = PreviewWebView()
        view.frame = NSRect(x: 0, y: 0, width: 600, height: 500)
        view.show(url, as: format)
        try await settle(view)
        return view
    }

    private static let hostileHead = """
        <meta http-equiv="refresh" content="1;url=HOST/refresh">
        <link rel="stylesheet" href="HOST/css"><link rel="preload" as="image" href="HOST/preload">
        <link rel="prefetch" href="HOST/prefetch"><link rel="preconnect" href="HOST"><link rel="icon" href="HOST/icon">
        <style>@import url(HOST/import); @font-face { font-family: x; src: url(HOST/font) } body { font-family: x; background: url(HOST/bg) }</style>
        <script src="HOST/js"></script><script>top.document.title = 'ran'; fetch('HOST/fetch')</script>
        """
    private static let hostileBody = """
        text<img src="HOST/img" srcset="HOST/srcset 2x" onerror="top.document.title = 'ran'"><iframe src="HOST/frame"></iframe>
        <iframe src="javascript:top.document.title='ran'"></iframe>
        <iframe srcdoc="<script>top.document.title='ran'</script><img src='HOST/srcdoc'>"></iframe>
        <iframe src="data:text/html,<script>fetch('HOST/data')</script><img src='HOST/data'>"></iframe>
        <video src="HOST/video" poster="HOST/poster" autoplay></video><audio src="HOST/audio" autoplay></audio>
        <object data="HOST/object"></object><embed src="HOST/embed">
        <svg onload="top.document.title = 'ran'"><image href="HOST/image"/><use href="HOST/use#a"/></svg>
        """
    private static let hostileSVG = """
        <svg xmlns="http://www.w3.org/2000/svg" onload="top.document.title = 'ran'"><script>top.document.title = 'ran'</script>
        <style>@import url(HOST/svg-css);</style><image href="HOST/svg-image"/><foreignObject><img xmlns="http://www.w3.org/1999/xhtml" src="HOST/svg-img"/></foreignObject></svg>
        """
    /// Reads a file next to the page's folder and puts its content into the title and into addresses.
    private static let transform = """
        <?xml version="1.0"?><?xml-stylesheet type="text/xsl" href="#s"?><!DOCTYPE x [<!ATTLIST xsl:stylesheet id ID #REQUIRED>]>
        <x><xsl:stylesheet id="s" version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform"><xsl:template match="/">
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>read:<xsl:value-of select="document('../secret.xml')"/></title>
        <link rel="preconnect" href="HOST/{document('../secret.xml')}"/></head><body><img src="HOST/{document('../secret.xml')}"/></body></html>
        </xsl:template></xsl:stylesheet></x>
        """

    private func checkIsQuiet(_ url: URL, as format: PreviewFormat, title: String, line: UInt = #line) async throws {
        connections = 0
        let view = try await open(url, as: format)
        XCTAssertEqual(view.title, title, url.lastPathComponent, line: line)
        XCTAssertEqual(connections, 0, "\(url.lastPathComponent) reached the network", line: line)
        XCTAssertEqual(view.url?.scheme, PreviewPage.scheme, line: line)
    }

    func testServerSeesOrdinaryWebViews() async throws {
        let view = WKWebView()
        view.loadHTMLString("<link rel=\"preconnect\" href=\"\(address)\">", baseURL: nil)
        try await settle(view)
        XCTAssertGreaterThan(connections, 0)
    }

    func testPagesRunNoScriptsAndStayOffTheNetwork() async throws {
        let html = "<title>quiet</title>" + Self.hostileHead + Self.hostileBody
        try await checkIsQuiet(try write("page/a.html", html), as: .html, title: "quiet")
        try await checkIsQuiet(try write("page/a.md", html), as: .markdown, title: "quiet")
        try await checkIsQuiet(try write("page/a.svg", Self.hostileSVG), as: .svg, title: "")
        let frames = "<title>quiet</title>" + ["a.html", "a.svg", "a.xml"].map { "<iframe src=\"\($0)\"></iframe>" }.joined()
        _ = try write("secret.xml", "<s>content</s>")
        _ = try write("page/a.xml", Self.transform)
        try await checkIsQuiet(try write("page/frames.html", frames), as: .html, title: "quiet")
    }

    func testTransformedPagesCannotReadOtherFiles() async throws {
        _ = try write("secret.xml", "<s>content</s>")
        try await checkIsQuiet(try write("page/a.xhtml", Self.transform), as: .html, title: "read:")
    }
}
