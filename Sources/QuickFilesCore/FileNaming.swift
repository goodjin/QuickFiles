import Foundation
import UniformTypeIdentifiers

public enum FileNaming {
    public enum Problem: LocalizedError, Equatable {
        case empty, reserved, illegalCharacter, tooLong

        public var errorDescription: String? {
            switch self {
            case .empty: return "名称不能为空。"
            case .reserved: return "名称不能是“.”或“..”。"
            case .illegalCharacter: return "名称不能包含“/”或“:”。"
            case .tooLong: return "名称太长。"
            }
        }
    }

    /// APFS counts UTF-16 units, not bytes, so 255 Chinese characters fit.
    private static let maximumLength = 255

    /// Turns line breaks that came along with pasted text into spaces. Other names are left alone.
    public static func singleLine(_ name: String) -> String {
        let lines = name.components(separatedBy: .newlines)
        guard lines.count > 1 else { return name }
        return lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    public static func validate(_ name: String) throws {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw Problem.empty }
        if name == "." || name == ".." { throw Problem.reserved }
        if name.contains("/") || name.contains(":") || name.contains("\0") { throw Problem.illegalCharacter }
        if name.utf16.count > maximumLength { throw Problem.tooLong }
    }

    /// Splits "a.txt" into ("a", "txt"). Folders and dotfiles keep their whole name as the stem.
    public static func split(_ name: String, isFolder: Bool) -> (stem: String, ext: String) {
        let ext = (name as NSString).pathExtension
        guard !isFolder, !ext.isEmpty else { return (name, "") }
        return ((name as NSString).deletingPathExtension, ext)
    }

    /// Typing "notes.md" over the selected part of "未命名.txt" means "notes.md", not "notes.md.txt".
    public static func newFileName(_ typed: String) -> String {
        let (stem, ext) = split(typed, isFolder: false)
        let inner = (stem as NSString).pathExtension
        guard ext == "txt", !inner.isEmpty else { return typed }
        // Not every source file type is known to the system, but "v1.2" or "2024.计划" is no extension.
        let looksLikeExtension = inner.range(of: "^[a-z][a-z0-9]{0,3}$", options: .regularExpression) != nil
        return looksLikeExtension || UTType(filenameExtension: inner)?.isDeclared == true ? stem : typed
    }

    /// "a.txt", then "a 2.txt", "a 3.txt"…
    public static func available(_ name: String, in folder: URL, isFolder: Bool) -> URL {
        let (stem, ext) = split(name, isFolder: isFolder)
        return firstFree(in: folder, ext: ext) { $0 == 1 ? stem : "\(stem) \($0)" }
    }

    /// "a.txt" becomes "a 副本.txt", then "a 副本 2.txt"… Copying a copy continues its numbering.
    public static func duplicate(_ name: String, in folder: URL, isFolder: Bool) -> URL {
        let (stem, ext) = split(name, isFolder: isFolder)
        let base = stem.replacingOccurrences(of: " 副本( \\d+)?$", with: "", options: .regularExpression)
        return firstFree(in: folder, ext: ext) { $0 == 1 ? "\(base) 副本" : "\(base) 副本 \($0)" }
    }

    private static func firstFree(in folder: URL, ext: String, stem: (Int) -> String) -> URL {
        var index = 1
        while true {
            let name = ext.isEmpty ? stem(index) : "\(stem(index)).\(ext)"
            let url = folder.appendingPathComponent(name)
            if !FileSystem.exists(url) { return url }
            index += 1
        }
    }
}
