import Foundation

/// The rows of a CSV or TSV file.
public struct DelimitedText: Equatable {
    public let header: [String]
    public let rows: [[String]]
    public let columnCount: Int
    /// Whether rows were left out because there are more than `maxRows`.
    public let isCut: Bool

    /// `isTruncated` says that `text` is only the beginning of the file, so its last row may be incomplete.
    public init(_ text: String, separator: UInt8? = nil, isTruncated: Bool = false, maxRows: Int = 100_000) {
        var text = text
        var (records, isCut) = text.withUTF8 { bytes in
            Self.parse(bytes, separator: separator ?? Self.guessSeparator(bytes), maxRecords: maxRows + 1)
        }
        if isTruncated, !isCut, records.count > 1 { records.removeLast() }
        header = records.first ?? []
        rows = Array(records.dropFirst())
        columnCount = records.reduce(0) { max($0, $1.count) }
        self.isCut = isCut
    }

    /// The rows as text that spreadsheets paste back into the same cells.
    public func copyText(of indexes: IndexSet) -> String {
        indexes.map { rows[$0].map(Self.cell).joined(separator: "\t") }.joined(separator: "\n")
    }

    private static func cell(_ text: String) -> String {
        let needsQuotes = text.utf8.first == quote || text.utf8.contains { $0 == UInt8(ascii: "\t") || $0 == newline || $0 == carriageReturn }
        return needsQuotes ? "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : text
    }

    private static let quote = UInt8(ascii: "\""), newline = UInt8(ascii: "\n"), carriageReturn = UInt8(ascii: "\r")

    /// The candidate that appears most often in the first line, outside quotes.
    static func guessSeparator(_ bytes: UnsafeBufferPointer<UInt8>) -> UInt8 {
        let candidates = [",", ";", "\t", "|"].map { UInt8(ascii: $0) }
        var counts = [0, 0, 0, 0], isQuoted = false
        for byte in bytes {
            if byte == quote {
                isQuoted.toggle()
            } else if !isQuoted {
                if byte == newline || byte == carriageReturn {
                    if counts.contains(where: { $0 > 0 }) { break }
                } else if let index = candidates.firstIndex(of: byte) {
                    counts[index] += 1
                }
            }
        }
        let best = counts.indices.max { counts[$0] < counts[$1] || counts[$0] == counts[$1] && $0 > $1 }!
        return candidates[best]
    }

    private static func parse(_ bytes: UnsafeBufferPointer<UInt8>, separator: UInt8, maxRecords: Int) -> ([[String]], Bool) {
        var records: [[String]] = [], record: [String] = []
        var index = 0
        let end = bytes.count

        while index < end {
            if record.isEmpty, bytes[index] == newline || bytes[index] == carriageReturn {
                index += 1
                continue
            }
            if records.count == maxRecords { return (records, true) }
            // One field per pass.
            if bytes[index] == quote {
                index += 1
                var field: [UInt8] = []
                while index < end {
                    let start = index
                    while index < end, bytes[index] != quote { index += 1 }
                    field.append(contentsOf: bytes[start..<index])
                    index += 1
                    guard index < end, bytes[index] == quote else { break }
                    field.append(quote)
                    index += 1
                }
                index = min(index, end)
                // Keep stray text after the closing quote.
                let start = index
                while index < end, !isFieldEnd(bytes[index], separator) { index += 1 }
                field.append(contentsOf: bytes[start..<index])
                record.append(String(decoding: field, as: UTF8.self))
            } else {
                let start = index
                while index < end, !isFieldEnd(bytes[index], separator) { index += 1 }
                record.append(String(decoding: bytes[start..<index], as: UTF8.self))
            }

            if index < end, bytes[index] == separator {
                index += 1
                if index < end { continue }
                record.append("")
            } else if index < end {
                index += bytes[index] == carriageReturn && index + 1 < end && bytes[index + 1] == newline ? 2 : 1
            }
            records.append(record)
            record = []
        }
        return (records, false)
    }

    @inline(__always)
    private static func isFieldEnd(_ byte: UInt8, _ separator: UInt8) -> Bool {
        byte == separator || byte == newline || byte == carriageReturn
    }
}
