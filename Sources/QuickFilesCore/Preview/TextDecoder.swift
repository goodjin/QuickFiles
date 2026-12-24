import Foundation

public enum TextDecoder {
    /// Decodes UTF-8, UTF-16 with a byte order mark, or GB18030, which Excel and older Windows programs write in Chinese.
    /// `isTruncated` allows the data to end in the middle of a character.
    public static func decode(_ data: Data, isTruncated: Bool = false) -> String {
        if let (encoding, markLength) = byteOrderMark(data) {
            return decode(data.dropFirst(markLength), encoding, isTruncated) ?? ""
        }
        return decode(data, .utf8, isTruncated)
            ?? decode(data, .gb18030, isTruncated)
            ?? String(data: data, encoding: .isoLatin1)
            ?? ""
    }

    /// Judges from the beginning of a file whether it is text.
    public static func looksLikeText(_ head: Data) -> Bool {
        if byteOrderMark(head) != nil { return true }
        return !head.contains { $0 < 0x20 && !(0x07...0x0D ~= $0) && $0 != 0x1B }
    }

    private static func byteOrderMark(_ data: Data) -> (String.Encoding, Int)? {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return (.utf8, 3) }
        if data.starts(with: [0xFF, 0xFE]) { return (.utf16LittleEndian, 2) }
        if data.starts(with: [0xFE, 0xFF]) { return (.utf16BigEndian, 2) }
        return nil
    }

    private static func decode(_ data: Data, _ encoding: String.Encoding, _ isTruncated: Bool) -> String? {
        for dropped in 0...(isTruncated ? min(3, data.count) : 0) {
            if let text = String(data: data.dropLast(dropped), encoding: encoding) { return text }
        }
        return nil
    }
}

extension String.Encoding {
    static let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
}
