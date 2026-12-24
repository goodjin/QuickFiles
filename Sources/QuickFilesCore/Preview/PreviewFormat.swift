import Foundation

/// File types that can be shown both as source text and rendered.
public enum PreviewFormat: String, CaseIterable {
    case html, markdown, svg, csv, json

    public init?(url: URL) {
        switch url.pathExtension.lowercased() {
        case "html", "htm", "xhtml": self = .html
        case "md", "markdown", "mdown", "mkd": self = .markdown
        case "svg": self = .svg
        case "csv", "tsv": self = .csv
        case "json", "geojson", "jsonl", "ndjson": self = .json
        default: return nil
        }
    }
}
