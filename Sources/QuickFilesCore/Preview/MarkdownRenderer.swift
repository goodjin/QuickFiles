import cmark_gfm
import cmark_gfm_extensions
import Foundation

public enum MarkdownRenderer {
    private static let registerExtensions: Void = cmark_gfm_core_extensions_ensure_registered()

    /// Renders GitHub flavored Markdown to an HTML fragment. HTML inside the Markdown is kept.
    public static func html(from markdown: String) -> String {
        _ = registerExtensions
        let (frontMatter, body) = splitFrontMatter(markdown)
        let options = CMARK_OPT_UNSAFE | CMARK_OPT_FOOTNOTES
        guard let parser = cmark_parser_new(options) else { return "" }
        defer { cmark_parser_free(parser) }
        for name in ["table", "strikethrough", "autolink", "tasklist"] {
            if let ext = cmark_find_syntax_extension(name) { cmark_parser_attach_syntax_extension(parser, ext) }
        }
        cmark_parser_feed(parser, body, body.utf8.count)
        guard let document = cmark_parser_finish(parser) else { return "" }
        defer { cmark_node_free(document) }
        guard let output = cmark_render_html(document, options, cmark_parser_get_syntax_extensions(parser)) else { return "" }
        defer { free(output) }
        let html = String(cString: output)
        guard let frontMatter else { return html }
        return "<pre class=\"front-matter\"><code>\(escape(frontMatter))</code></pre>\n" + html
    }

    public static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Metadata between `---` lines at the top, which Markdown would otherwise show as a heading.
    private static func splitFrontMatter(_ text: String) -> (String?, String) {
        guard text.hasPrefix("---"),
              let expression = try? NSRegularExpression(
                pattern: #"\A---[ \t]*\r?\n(.*?)\r?\n---[ \t]*(?:\r?\n|\z)"#, options: .dotMatchesLineSeparators),
              let match = expression.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)),
              let whole = Range(match.range, in: text), let content = Range(match.range(at: 1), in: text)
        else { return (nil, text) }
        return (String(text[content]), String(text[whole.upperBound...]))
    }
}
