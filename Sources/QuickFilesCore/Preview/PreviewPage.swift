import Foundation
import UniformTypeIdentifiers

/// Serves local files to the preview's web view under a private address, so that pages can use the
/// pictures and styles next to them while scripts and the network stay off.
public enum PreviewPage {
    public static let scheme = "quickfiles-preview"

    /// Nothing may run or be fetched from the network just because a file was selected.
    /// The sandbox also keeps XSLT in a page from reading other files.
    public static let securityPolicy =
        "default-src \(scheme): data: blob:; style-src \(scheme): data: 'unsafe-inline'; script-src 'none'; form-action 'none'; sandbox allow-popups allow-top-navigation-by-user-activation"

    /// Blocks what the policy does not cover: `preconnect` and `dns-prefetch` links reach the network despite it.
    public static let contentRules = """
        [{"trigger": {"url-filter": ".*"}, "action": {"type": "block"}},
         {"trigger": {"url-filter": "^\(scheme):"}, "action": {"type": "ignore-previous-rules"}},
         {"trigger": {"url-filter": "^data:"}, "action": {"type": "ignore-previous-rules"}}]
        """

    private static let maxResourceSize = 64 << 20

    public struct Response {
        public let data: Data
        public let contentType: String
    }

    public static func address(of file: URL, as format: PreviewFormat? = nil) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "local"
        components.path = file.path
        components.queryItems = format.map { [URLQueryItem(name: "format", value: $0.rawValue)] }
        return components.url!
    }

    public static func file(at address: URL) -> URL? {
        guard address.scheme == scheme, let path = URLComponents(url: address, resolvingAgainstBaseURL: false)?.path,
              !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path)
    }

    public static func response(to address: URL) throws -> Response {
        guard let file = file(at: address) else { throw CocoaError(.fileNoSuchFile) }
        let values = try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true
            ? file.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            : file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else { throw CocoaError(.fileReadUnknown) }
        guard (values.fileSize ?? 0) <= maxResourceSize else { throw CocoaError(.fileReadTooLarge) }

        let format = URLComponents(url: address, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "format" }?.value.flatMap(PreviewFormat.init)
        switch format {
        case .markdown:
            let body = MarkdownRenderer.html(from: TextDecoder.decode(try Data(contentsOf: file)))
            return page("<article>\(body)</article>", style: markdownStyle)
        case .svg:
            let source = MarkdownRenderer.escape(self.address(of: file).absoluteString)
            return page("<img src=\"\(source)\" alt=\"\">", style: pictureStyle)
        case .html:
            let data = try Data(contentsOf: file)
            // A page in an older encoding usually names it; everything else is decoded here.
            if String(data: data, encoding: .utf8) == nil, namesEncoding(data) {
                return Response(data: data, contentType: htmlType(file))
            }
            return Response(data: Data(TextDecoder.decode(data).utf8), contentType: htmlType(file) + "; charset=utf-8")
        default:
            let type = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            return Response(data: try Data(contentsOf: file), contentType: type)
        }
    }

    private static func htmlType(_ file: URL) -> String {
        file.pathExtension.lowercased() == "xhtml" ? "application/xhtml+xml" : "text/html"
    }

    private static func namesEncoding(_ data: Data) -> Bool {
        String(decoding: data.prefix(1024), as: UTF8.self).range(of: "charset=|encoding=", options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func page(_ body: String, style: String) -> Response {
        let html = "<!doctype html><html><head><meta charset=\"utf-8\"><style>\(style)</style></head><body>\(body)</body></html>"
        return Response(data: Data(html.utf8), contentType: "text/html; charset=utf-8")
    }

    private static let pictureStyle = """
        :root { color-scheme: light dark }
        html, body { height: 100%; margin: 0 }
        body { display: flex; align-items: center; justify-content: center; padding: 16px; box-sizing: border-box }
        img { width: 100%; height: 100%; object-fit: contain }
        """

    private static let markdownStyle = """
        :root { color-scheme: light dark; --line: #e3e3e5; --soft: rgb(0 0 0 / .05); --quiet: #6e6e73; --link: #0a66d0 }
        @media (prefers-color-scheme: dark) { :root { --line: #44474a; --soft: rgb(255 255 255 / .07); --quiet: #a1a1a6; --link: #6cb0ff } }
        body { margin: 0; font: 13px/1.65 -apple-system, "PingFang SC", sans-serif; overflow-wrap: break-word }
        article { max-width: 760px; margin: 0 auto; padding: 10px 16px 40px }
        article > :first-child { margin-top: 0 }
        h1, h2, h3, h4, h5, h6 { line-height: 1.3; margin: 1.5em 0 .6em; font-weight: 600 }
        h1 { font-size: 1.75em } h2 { font-size: 1.4em } h3 { font-size: 1.17em } h4, h5, h6 { font-size: 1em }
        h1, h2 { padding-bottom: .3em; border-bottom: 1px solid var(--line) }
        p, ul, ol, pre, table, blockquote { margin: 0 0 1em }
        ul, ol { padding-left: 1.7em } li + li { margin-top: .2em }
        li:has(> input[type=checkbox]) { list-style: none; margin-left: -1.4em }
        a { color: var(--link); text-decoration: none } a:hover { text-decoration: underline }
        code { font: .88em ui-monospace, Menlo, monospace; background: var(--soft); padding: .15em .35em; border-radius: 4px }
        pre { background: var(--soft); padding: 12px 14px; border-radius: 8px; overflow-x: auto; line-height: 1.5 }
        pre code { background: none; padding: 0 }
        .front-matter { color: var(--quiet) }
        blockquote { margin-left: 0; padding-left: 14px; border-left: 3px solid var(--line); color: var(--quiet) }
        table { display: block; overflow-x: auto; border-collapse: collapse }
        th, td { border: 1px solid var(--line); padding: 5px 11px } th { background: var(--soft); font-weight: 600 }
        img { max-width: 100% } hr { border: 0; border-top: 1px solid var(--line); margin: 1.8em 0 }
        """
}
