import Foundation

/// Finds Chinese names by typing pinyin, in full or just the first letters: `xiangmu` or `xm` for 项目.
public enum Pinyin {
    /// Whether the name starts with `query`, as written or in pinyin.
    public static func hasPrefix(_ name: String, _ query: String) -> Bool {
        let options: String.CompareOptions = [.anchored, .caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        return name.range(of: query, options: options) != nil || matchPosition(name, query) == 0
    }

    /// The character at which the pinyin of `name` starts matching `query`. Nil means no match.
    static func matchPosition(_ name: String, _ query: String) -> Int? {
        let query = query.lowercased().filter { $0 != " " }
        guard !query.isEmpty, query.allSatisfy(\.isASCII), name.unicodeScalars.contains(where: \.properties.isIdeographic) else { return nil }
        let syllables = name.lowercased().filter { $0 != " " }.map(syllable)
        return syllables.indices.first { start in
            let rest = syllables[start...]
            return rest.joined().hasPrefix(query) || String(rest.compactMap(\.first)).hasPrefix(query)
        }
    }

    private static func syllable(_ character: Character) -> String {
        guard character.unicodeScalars.contains(where: \.properties.isIdeographic),
              let latin = String(character).applyingTransform(.mandarinToLatin, reverse: false) else { return String(character) }
        // Input methods type ü as v.
        let toneless = latin.decomposedStringWithCanonicalMapping.replacingOccurrences(of: "u\u{308}", with: "v", options: .literal)
        return toneless.applyingTransform(.stripDiacritics, reverse: false)?.lowercased() ?? toneless
    }
}
