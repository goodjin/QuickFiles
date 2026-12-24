import Foundation

/// A value in a JSON file. Unlike `JSONSerialization` this keeps the order of keys and numbers exactly as written.
public final class JSONNode {
    public enum Value {
        case object([JSONNode]), array([JSONNode])
        case string(String), number(String), bool(Bool), null
        /// Part of a long array or object. Only made by `grouped`.
        case range([JSONNode])
    }

    public let key: String?
    public let value: Value

    init(key: String?, value: Value) {
        self.key = key
        self.value = value
    }

    public var children: [JSONNode] {
        switch value {
        case .object(let children), .array(let children), .range(let children): return children
        default: return []
        }
    }

    /// The children as a tree view shows them. Outline views are slow with very many rows on one level.
    public private(set) lazy var groupedChildren = {
        if case .range(let nodes) = value { return nodes }
        return Self.grouped(children)
    }()

    static let groupSize = 1000

    /// Splits a long list into ranges that can be opened one at a time.
    public static func grouped(_ nodes: [JSONNode]) -> [JSONNode] {
        guard nodes.count > groupSize else { return nodes }
        return stride(from: 0, to: nodes.count, by: groupSize).map { start in
            let end = min(start + groupSize, nodes.count)
            return JSONNode(key: "\(start) – \(end - 1)", value: .range(Array(nodes[start..<end])))
        }
    }

    public struct ParseError: Error, Equatable {
        public let line: Int
    }

    /// Parses one value, or with `allowsMany` any number of them, as in JSON Lines files.
    public static func parse(_ text: String, allowsMany: Bool = false) throws -> [JSONNode] {
        var text = text
        return try text.withUTF8 { bytes in
            var parser = Parser(bytes: bytes)
            do {
                return try parser.parseAll(allowsMany: allowsMany)
            } catch is Parser.Failure {
                let line = bytes.prefix(parser.index).reduce(1) { $1 == UInt8(ascii: "\n") ? $0 + 1 : $0 }
                throw ParseError(line: line)
            }
        }
    }
}

private struct Parser {
    struct Failure: Error {}

    private static let maxDepth = 512
    let bytes: UnsafeBufferPointer<UInt8>
    var index = 0

    init(bytes: UnsafeBufferPointer<UInt8>) { self.bytes = bytes }

    private var current: UInt8? { index < bytes.count ? bytes[index] : nil }

    mutating func parseAll(allowsMany: Bool) throws -> [JSONNode] {
        var nodes: [JSONNode] = []
        skipSpace()
        repeat {
            nodes.append(JSONNode(key: nil, value: try value(depth: 0)))
            let end = index
            skipSpace()
            if current != nil, !bytes[end..<index].contains(0x0A) { throw Failure() }
        } while allowsMany && current != nil
        if current != nil { throw Failure() }
        return nodes
    }

    private mutating func skipSpace() {
        while let byte = current, byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 { index += 1 }
    }

    private mutating func take(_ character: Unicode.Scalar) -> Bool {
        guard current == UInt8(ascii: character) else { return false }
        index += 1
        return true
    }

    private mutating func value(depth: Int) throws -> JSONNode.Value {
        guard let first = current, depth < Self.maxDepth else { throw Failure() }
        switch first {
        case UInt8(ascii: "{"):
            return .object(try members(until: "}") { parser in
                let key = try parser.string()
                parser.skipSpace()
                guard parser.take(":") else { throw Failure() }
                parser.skipSpace()
                return JSONNode(key: key, value: try parser.value(depth: depth + 1))
            })
        case UInt8(ascii: "["):
            return .array(try members(until: "]") { JSONNode(key: nil, value: try $0.value(depth: depth + 1)) })
        case UInt8(ascii: "\""): return .string(try string())
        case UInt8(ascii: "t"): try word("true"); return .bool(true)
        case UInt8(ascii: "f"): try word("false"); return .bool(false)
        case UInt8(ascii: "n"): try word("null"); return .null
        default: return .number(try number())
        }
    }

    private mutating func members(until end: Unicode.Scalar, _ member: (inout Parser) throws -> JSONNode) throws -> [JSONNode] {
        index += 1
        var nodes: [JSONNode] = []
        skipSpace()
        if take(end) { return nodes }
        while true {
            skipSpace()
            nodes.append(try member(&self))
            skipSpace()
            if take(end) { return nodes }
            guard take(",") else { throw Failure() }
        }
    }

    private mutating func word(_ word: StaticString) throws {
        for offset in 0..<word.utf8CodeUnitCount {
            guard current == word.utf8Start[offset] else { throw Failure() }
            index += 1
        }
    }

    private mutating func number() throws -> String {
        let start = index
        _ = take("-")
        if !take("0") { try digits() }
        if take(".") { try digits() }
        if take("e") || take("E") {
            if !take("-") { _ = take("+") }
            try digits()
        }
        return String(decoding: bytes[start..<index], as: UTF8.self)
    }

    private mutating func digits() throws {
        let start = index
        while let byte = current, 0x30...0x39 ~= byte { index += 1 }
        if index == start { throw Failure() }
    }

    private mutating func string() throws -> String {
        guard take("\"") else { throw Failure() }
        let start = index
        while let byte = current, byte != UInt8(ascii: "\""), byte != UInt8(ascii: "\\"), byte >= 0x20 { index += 1 }
        if current == UInt8(ascii: "\"") {
            index += 1
            return String(decoding: bytes[start..<index - 1], as: UTF8.self)
        }

        // Escapes can form surrogate pairs, so collect UTF-16.
        var units = Array(String(decoding: bytes[start..<index], as: UTF8.self).utf16)
        while let byte = current {
            if byte < 0x20 { throw Failure() }
            index += 1
            if byte == UInt8(ascii: "\"") { return String(decoding: units, as: UTF16.self) }
            if byte == UInt8(ascii: "\\") {
                units.append(try escape())
            } else {
                let start = index - 1
                while let next = current, next != UInt8(ascii: "\""), next != UInt8(ascii: "\\"), next >= 0x20 { index += 1 }
                units.append(contentsOf: String(decoding: bytes[start..<index], as: UTF8.self).utf16)
            }
        }
        throw Failure()
    }

    private mutating func escape() throws -> UInt16 {
        guard let byte = current else { throw Failure() }
        index += 1
        switch byte {
        case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): return UInt16(byte)
        case UInt8(ascii: "b"): return 0x08
        case UInt8(ascii: "f"): return 0x0C
        case UInt8(ascii: "n"): return 0x0A
        case UInt8(ascii: "r"): return 0x0D
        case UInt8(ascii: "t"): return 0x09
        case UInt8(ascii: "u"):
            var unit: UInt16 = 0
            for _ in 0..<4 {
                guard let byte = current, let digit = Character(Unicode.Scalar(byte)).hexDigitValue else { throw Failure() }
                unit = unit << 4 | UInt16(digit)
                index += 1
            }
            return unit
        default: throw Failure()
        }
    }
}
