import Foundation
import UniformTypeIdentifiers

/// What the preview pane shows for one file.
public struct FilePreview {
    public enum Content {
        case message(String)
        case text(String)
        /// A page that `PreviewPage` produces.
        case web(PreviewFormat)
        case table(DelimitedText)
        case json([JSONNode])
        /// Everything macOS has its own preview for, such as images, PDF, media and Office documents.
        case quickLook
    }

    public var content: Content
    /// Set when only part of the file is shown, or it could not be rendered.
    public var notice: String?

    static let maxTextSize = 2 << 20
    /// A line is laid out in one go, so minified files with huge lines are cut much earlier.
    static let maxLineLength = 50_000
    static let maxLongLineTextSize = 128 << 10
    public static let maxTableColumns = 200
    static let maxTableSize = 16 << 20
    static let maxJSONSize = 16 << 20
    static let maxPageSize = 8 << 20

    init(_ content: Content, notice: String? = nil) {
        self.content = content
        self.notice = notice
    }

    public init(message: String) { self.init(.message(message)) }

    /// Reads and prepares a preview. Slow for large files, so call it off the main thread.
    public static func load(_ url: URL, showsSource: Bool) -> FilePreview {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return FilePreview(.message("找不到这个文件")) }
        if info.st_mode & S_IFMT == S_IFDIR { return FilePreview(.quickLook) }
        // Reading a pipe or device could block forever.
        guard info.st_mode & S_IFMT == S_IFREG else { return FilePreview(.message("无法预览这种文件")) }
        if info.st_flags & UInt32(SF_DATALESS) != 0 { return FilePreview(.message("文件还没有下载到这台 Mac")) }
        if info.st_size == 0 { return FilePreview(.message("空文件")) }

        let size = Int(info.st_size)
        do {
            if let format = PreviewFormat(url: url) {
                return showsSource ? try source(url, size) : try rendered(url, size, format)
            }
            if hasRichPreview(url) { return FilePreview(.quickLook) }
            return TextDecoder.looksLikeText(try read(url, upTo: 8192)) ? try source(url, size) : FilePreview(.quickLook)
        } catch let error as CocoaError where [.fileReadNoPermission, .fileWriteNoPermission].contains(error.code) {
            // `FileHandle` reports a missing permission to write even when it only reads.
            return FilePreview(.message("没有读取这个文件的权限"))
        } catch {
            return FilePreview(.message("无法读取这个文件\n\(error.localizedDescription)"))
        }
    }

    /// Types stored as text that are better shown as documents or pictures.
    private static func hasRichPreview(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return [.pdf, .rtf, .image].contains { type.conforms(to: $0) }
    }

    private static func rendered(_ url: URL, _ size: Int, _ format: PreviewFormat) throws -> FilePreview {
        switch format {
        case .html, .markdown, .svg:
            guard size <= maxPageSize else { return try source(url, size, notice: "文件太大，只能查看源码") }
            // The web view would keep the previous page if it could not read this one.
            _ = try read(url, upTo: 1)
            return FilePreview(.web(format))
        case .csv:
            let isTruncated = size > maxTableSize
            let text = TextDecoder.decode(try read(url, upTo: maxTableSize), isTruncated: isTruncated)
            let separator = url.pathExtension.lowercased() == "tsv" ? UInt8(ascii: "\t") : nil
            let table = DelimitedText(text, separator: separator, isTruncated: isTruncated)
            let limits = [
                isTruncated || table.isCut ? "前 \(table.rows.count) 行" : nil,
                table.columnCount > maxTableColumns ? "前 \(maxTableColumns) 列" : nil,
            ].compactMap { $0 }
            return FilePreview(.table(table), notice: limits.isEmpty ? nil : "文件较大，只显示" + limits.joined(separator: "、"))
        case .json:
            guard size <= maxJSONSize else { return try source(url, size, notice: "文件太大，只能查看源码") }
            let isLines = ["jsonl", "ndjson"].contains(url.pathExtension.lowercased())
            do {
                return FilePreview(.json(try JSONNode.parse(TextDecoder.decode(try read(url, upTo: size)), allowsMany: isLines)))
            } catch let error as JSONNode.ParseError {
                return try source(url, size, notice: "第 \(error.line) 行的 JSON 格式有误，已显示源码")
            }
        }
    }

    private static func source(_ url: URL, _ size: Int, notice: String? = nil) throws -> FilePreview {
        var data = try read(url, upTo: maxTextSize)
        if data.count > maxLongLineTextSize, hasLongLine(data) { data = data.prefix(maxLongLineTextSize) }
        let isTruncated = data.count < size
        let text = TextDecoder.decode(data, isTruncated: isTruncated)
        let shown = ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .memory)
        let parts = [notice, isTruncated ? "只显示前 \(shown)" : nil].compactMap { $0 }
        return FilePreview(.text(text), notice: parts.isEmpty ? nil : parts.joined(separator: "，"))
    }

    private static func hasLongLine(_ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            var length = 0
            for byte in bytes {
                length = byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\r") ? 0 : length + 1
                if length > maxLineLength { return true }
            }
            return false
        }
    }

    private static func read(_ url: URL, upTo count: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try handle.read(upToCount: count) ?? Data()
    }
}
