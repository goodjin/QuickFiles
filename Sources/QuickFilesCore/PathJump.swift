import Foundation

/// Turns what the user types in the path bar into a destination and suggestions.
public enum PathJump {
    public enum Destination: Equatable {
        case folder(URL)
        case file(URL)
    }

    /// Whether the text spells out a path, as opposed to a few letters of a folder name.
    public static func isPath(_ text: String) -> Bool {
        text.contains("/") || text.hasPrefix("~") || text == ".."
    }

    public static func expand(_ text: String, relativeTo folder: URL, home: URL) -> URL {
        let path: String
        if text == "~" {
            path = home.path
        } else if text.hasPrefix("~/") {
            path = home.path + text.dropFirst()
        } else if text.hasPrefix("/") {
            path = text
        } else {
            path = folder.path + "/" + text
        }
        return URL(fileURLWithPath: path).standardizedFileURL
    }

    /// The exact place `text` names, if it exists.
    public static func destination(for text: String, relativeTo folder: URL, home: URL) -> Destination? {
        let text = clean(text)
        guard !text.isEmpty else { return nil }
        // A path copied from a terminal may have its spaces escaped.
        let unescaped = text.replacingOccurrences(of: #"\\(.)"#, with: "$1", options: .regularExpression)
        for text in text == unescaped ? [text] : [text, unescaped] {
            let url = expand(text, relativeTo: folder, home: home)
            if FileSystem.isDirectory(url) { return .folder(FileSystem.withNamesOnDisk(url)) }
            if FileSystem.exists(url) { return .file(FileSystem.withNamesOnDisk(url)) }
        }
        return nil
    }

    /// Accepts paths pasted from a terminal or browser: surrounding quotes and file:// URLs.
    public static func clean(_ text: String) -> String {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for quote in ["\"", "'"] where text.count > 1 && text.hasPrefix(quote) && text.hasSuffix(quote) {
            text = String(text.dropFirst().dropLast())
        }
        if text.hasPrefix("file://"), let url = URL(string: text) { return url.path }
        return text
    }

    public static func suggestions(
        for text: String, relativeTo folder: URL, home: URL,
        known: [URL], showHidden: Bool = false, limit: Int = 12
    ) -> [URL] {
        let text = clean(text)
        guard !text.isEmpty else { return [] }

        if isPath(text) {
            let parent: URL, query: String
            if text == "~" || text == ".." || text.hasSuffix("/") {
                parent = expand(text, relativeTo: folder, home: home)
                query = ""
            } else {
                let slash = text.lastIndex(of: "/") ?? text.startIndex
                parent = expand(String(text[...slash]), relativeTo: folder, home: home)
                query = String(text[text.index(after: slash)...])
            }
            return rank(subfolders(of: FileSystem.withNamesOnDisk(parent), showHidden: showHidden || query.hasPrefix(".")), query, limit)
        }

        var seen = Set<String>()
        let candidates = (subfolders(of: folder, showHidden: showHidden) + known)
            .filter { $0.path != folder.path && seen.insert($0.path).inserted }
        return rank(candidates, text, limit)
    }

    private static func subfolders(of folder: URL, showHidden: Bool) -> [URL] {
        let items = (try? DirectoryLister.items(in: folder, showHidden: showHidden)) ?? []
        return DirectoryLister.sorted(items.filter(\.isFolder), by: SortOrder()).map(\.url)
    }

    private static func rank(_ urls: [URL], _ query: String, _ limit: Int) -> [URL] {
        guard !query.isEmpty else { return Array(urls.prefix(limit)) }
        return urls.enumerated()
            .compactMap { index, url in score(url.lastPathComponent, query).map { (index, url, $0) } }
            .sorted { ($0.2, $0.0) < ($1.2, $1.0) }
            .prefix(limit)
            .map(\.1)
    }

    /// Lower is better: exact, then prefix, then substring, then pinyin, then letters in order. Nil means no match.
    static func score(_ name: String, _ query: String) -> Int? {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        if name.compare(query, options: options) == .orderedSame { return 0 }
        if let range = name.range(of: query, options: options) {
            return range.lowerBound == name.startIndex ? 1 : 2
        }
        if let position = Pinyin.matchPosition(name, query) { return position == 0 ? 3 : 4 }
        var rest = Substring(name.lowercased())
        for character in query.lowercased() {
            guard let index = rest.firstIndex(of: character) else { return nil }
            rest = rest[rest.index(after: index)...]
        }
        return 5
    }
}
