import Foundation
import UniformTypeIdentifiers

/// Broad file types that the list tells apart by symbol and color.
public enum FileCategory: CaseIterable {
    case folder, code, image, media, archive, document, app, other

    public init(_ item: FileItem) {
        self = item.isFolder ? .folder : Self.category(forExtension: item.url.pathExtension.lowercased())
    }

    /// Extensions the system does not know, or takes for something else: `.ts` is a video stream to it.
    private static let overrides: [String: FileCategory] = {
        var result: [String: FileCategory] = [:]
        for name in ["ts", "tsx", "jsx", "vue", "go", "rs", "kt", "toml", "lock", "sql", "scss", "css", "json", "yml", "yaml", "xml", "plist"] {
            result[name] = .code
        }
        for name in ["rar", "7z", "dmg", "iso", "pkg", "xz", "zst"] { result[name] = .archive }
        for name in ["md", "pages", "numbers", "key"] { result[name] = .document }
        return result
    }()

    private static let types: [(UTType, FileCategory)] = [
        (.application, .app), (.image, .image), (.audiovisualContent, .media), (.archive, .archive),
        (.sourceCode, .code), (.script, .code), (.html, .document), (.pdf, .document),
        (.presentation, .document), (.spreadsheet, .document), (.text, .document), (.compositeContent, .document),
    ]

    private static let lock = NSLock()
    private static var cache = overrides

    static func category(forExtension name: String) -> FileCategory {
        guard !name.isEmpty else { return .other }
        lock.lock()
        defer { lock.unlock() }
        if let known = cache[name] { return known }
        let type = UTType(filenameExtension: name) ?? UTType(filenameExtension: name, conformingTo: .package)
        let category = type.flatMap { type in types.first { type.conforms(to: $0.0) }?.1 } ?? .other
        cache[name] = category
        return category
    }
}
