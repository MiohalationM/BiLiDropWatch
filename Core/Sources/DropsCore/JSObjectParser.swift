import Foundation

/// Insertion-ordered JSON object preserving key order from parsed JS/JSON literals while offering O(1) lookup.
public struct OrderedJSONObject: Sendable, Equatable {
    public let keys: [String]
    public let values: [String: JSONValue]

    public init(entries: [(String, JSONValue)]) {
        var orderedKeys: [String] = []
        var map: [String: JSONValue] = [:]
        orderedKeys.reserveCapacity(entries.count)
        map.reserveCapacity(entries.count)
        for (key, value) in entries {
            if map[key] == nil {
                orderedKeys.append(key)
            }
            map[key] = value
        }
        self.keys = orderedKeys
        self.values = map
    }

    public var entries: [(key: String, value: JSONValue)] {
        keys.compactMap { key in
            values[key].map { (key: key, value: $0) }
        }
    }

    public subscript(key: String) -> JSONValue? {
        values[key]
    }
}

/// Sendable JSON/JS-object AST value for parsing Bilibili embedded activity state literals.
public enum JSONValue: Sendable, Equatable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])
    case orderedObject(OrderedJSONObject)

    public static func == (lhs: JSONValue, rhs: JSONValue) -> Bool {
        switch (lhs, rhs) {
        case (.null, .null): return true
        case (.bool(let a), .bool(let b)): return a == b
        case (.int(let a), .int(let b)): return a == b
        case (.double(let a), .double(let b)): return a == b
        case (.string(let a), .string(let b)): return a == b
        case (.array(let a), .array(let b)): return a == b
        case (.object(let a), .object(let b)): return a == b
        case (.orderedObject(let a), .orderedObject(let b)): return a.values == b.values
        case (.object(let a), .orderedObject(let b)): return a == b.values
        case (.orderedObject(let a), .object(let b)): return a.values == b
        default: return false
        }
    }

    public var objectValue: [String: JSONValue]? {
        switch self {
        case .object(let map): return map
        case .orderedObject(let ordered): return ordered.values
        default: return nil
        }
    }

    /// Key-value entries in deterministic order: preserves source insertion order for parsed JS objects,
    /// and sorts keys lexicographically for unordered `.object` dictionaries.
    public var orderedObjectEntries: [(key: String, value: JSONValue)]? {
        switch self {
        case .orderedObject(let ordered):
            return ordered.entries
        case .object(let map):
            return map.keys.sorted().compactMap { key in
                map[key].map { (key: key, value: $0) }
            }
        default:
            return nil
        }
    }

    public var orderedObjectValues: [JSONValue]? {
        orderedObjectEntries?.map(\.value)
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let items) = self { return items }
        return nil
    }

    private static func safeInt64(from value: Double) -> Int64? {
        guard value.isFinite,
              value >= Double(Int64.min),
              value < Double(Int64.max) else {
            return nil
        }
        return Int64(value)
    }

    private static func safeInt(from value: Double) -> Int? {
        guard let i64 = safeInt64(from: value) else { return nil }
        return Int(exactly: i64)
    }

    public var stringValue: String? {
        switch self {
        case .string(let value): return value
        case .int(let value): return String(value)
        case .double(let value):
            if let i64 = Self.safeInt64(from: value), value == Double(i64) {
                return String(i64)
            }
            return String(value)
        default: return nil
        }
    }

    public var nonEmptyStringValue: String? {
        guard let text = stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        return text
    }

    public var intValue: Int? {
        switch self {
        case .int(let value): return Int(exactly: value)
        case .double(let value): return Self.safeInt(from: value)
        case .string(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let value = Int(trimmed) { return value }
            if let dbl = Double(trimmed) { return Self.safeInt(from: dbl) }
            return nil
        case .bool(let flag): return flag ? 1 : 0
        default: return nil
        }
    }

    public var int64Value: Int64? {
        switch self {
        case .int(let value): return value
        case .double(let value): return Self.safeInt64(from: value)
        case .string(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let value = Int64(trimmed) { return value }
            if let dbl = Double(trimmed) { return Self.safeInt64(from: dbl) }
            return nil
        case .bool(let flag): return flag ? 1 : 0
        default: return nil
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .double(let value): return value
        case .int(let value): return Double(value)
        case .string(let text):
            return Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
        default: return nil
        }
    }

    public var boolValue: Bool? {
        switch self {
        case .bool(let flag): return flag
        case .int(let value): return value != 0
        case .string(let text):
            switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: return nil
            }
        default: return nil
        }
    }

    public subscript(key: String) -> JSONValue? {
        objectValue?[key]
    }

    public static func from(_ foundation: Any) -> JSONValue? {
        switch foundation {
        case is NSNull:
            return .null
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return .bool(number.boolValue)
            }
            let objCType = String(cString: number.objCType)
            if objCType == "d" || objCType == "f" {
                return .double(number.doubleValue)
            }
            return .int(number.int64Value)
        case let text as String:
            return .string(text)
        case let list as [Any]:
            return .array(list.compactMap(JSONValue.from))
        case let dict as [String: Any]:
            var result: [String: JSONValue] = [:]
            result.reserveCapacity(dict.count)
            for (k, v) in dict {
                if let parsed = JSONValue.from(v) {
                    result[k] = parsed
                }
            }
            return .object(result)
        default:
            return nil
        }
    }
}

/// Pure-Swift parser for JavaScript object literals used by Bilibili's embedded page state (`!0`, `!1`, single quotes, unquoted keys, trailing commas, comments).
public enum JSObjectParser: Sendable {
    public static func parse(_ source: String) -> JSONValue? {
        var parser = Parser(source)
        parser.skipWhitespaceAndComments()
        guard let value = parser.parseValue() else { return nil }
        return value
    }

    /// Scan HTML for `<marker> = { ... }` assignments and parse each balanced object literal.
    public static func extractAssignedObjects(
        in html: String,
        markers: [String] = ["window.__BILIACT_EVAPAGEDATA__", "__BILIACT_EVAPAGEDATA__", "window.__initialState", "__INITIAL_STATE__"]
    ) -> [JSONValue] {
        var results: [JSONValue] = []
        var seenRaw = Set<String>()
        for marker in markers {
            var searchStart = html.startIndex
            while let markerRange = html.range(of: marker, range: searchStart..<html.endIndex) {
                var cursor = markerRange.upperBound
                while cursor < html.endIndex && html[cursor].isWhitespace {
                    cursor = html.index(after: cursor)
                }
                // Also tolerate optional `]` if someone used `window["..."]` or similar, or direct `=`
                if cursor < html.endIndex && html[cursor] == "]" {
                    cursor = html.index(after: cursor)
                    while cursor < html.endIndex && html[cursor].isWhitespace {
                        cursor = html.index(after: cursor)
                    }
                }
                guard cursor < html.endIndex, html[cursor] == "=" else {
                    searchStart = markerRange.upperBound
                    continue
                }
                var braceStart = html.index(after: cursor)
                while braceStart < html.endIndex && html[braceStart].isWhitespace {
                    braceStart = html.index(after: braceStart)
                }
                guard braceStart < html.endIndex, html[braceStart] == "{" else {
                    searchStart = html.index(after: cursor)
                    continue
                }
                guard let objectEnd = findObjectEnd(in: html, from: braceStart) else {
                    searchStart = html.index(after: braceStart)
                    continue
                }
                let raw = String(html[braceStart..<objectEnd])
                searchStart = objectEnd
                guard seenRaw.insert(raw).inserted else { continue }
                if let parsed = parse(raw), parsed.objectValue != nil {
                    results.append(parsed)
                }
            }
        }
        return results
    }

    static func findObjectEnd(in text: String, from start: String.Index) -> String.Index? {
        var depth = 0
        var quote: Character?
        var escaped = false
        var index = start
        while index < text.endIndex {
            let ch = text[index]
            if let q = quote {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == q {
                    quote = nil
                }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch == "{" {
                depth += 1
            } else if ch == "}" {
                depth -= 1
                if depth == 0 {
                    return text.index(after: index)
                }
            }
            index = text.index(after: index)
        }
        return nil
    }

    private struct Parser {
        private let chars: [UnicodeScalar]
        private var pos = 0

        init(_ text: String) {
            self.chars = Array(text.unicodeScalars)
        }

        mutating func skipWhitespaceAndComments() {
            while pos < chars.count {
                let c = chars[pos]
                if c == " " || c == "\t" || c == "\n" || c == "\r" || c == "\u{FEFF}" {
                    pos += 1
                    continue
                }
                if c == "/" && pos + 1 < chars.count {
                    if chars[pos + 1] == "/" {
                        pos += 2
                        while pos < chars.count && chars[pos] != "\n" && chars[pos] != "\r" {
                            pos += 1
                        }
                        continue
                    }
                    if chars[pos + 1] == "*" {
                        pos += 2
                        while pos + 1 < chars.count {
                            if chars[pos] == "*" && chars[pos + 1] == "/" {
                                pos += 2
                                break
                            }
                            pos += 1
                        }
                        continue
                    }
                }
                break
            }
        }

        mutating func parseValue() -> JSONValue? {
            skipWhitespaceAndComments()
            guard pos < chars.count else { return nil }
            let ch = chars[pos]
            switch ch {
            case "{":
                return parseObject()
            case "[":
                return parseArray()
            case "\"", "'":
                return parseString(quote: ch).map { .string($0) }
            case "!":
                if pos + 1 < chars.count {
                    if chars[pos + 1] == "0" {
                        pos += 2
                        return .bool(true)
                    }
                    if chars[pos + 1] == "1" {
                        pos += 2
                        return .bool(false)
                    }
                }
                return nil
            case "+", "-":
                let saved = pos
                pos += 1
                skipWhitespaceAndComments()
                if let ident = parseIdentifier(), ident == "Infinity" || ident == "NaN" {
                    return .null
                }
                pos = saved
                return parseNumber()
            case "0"..."9", ".":
                return parseNumber()
            default:
                if let ident = parseIdentifier() {
                    switch ident {
                    case "true": return .bool(true)
                    case "false": return .bool(false)
                    case "null", "undefined", "NaN", "Infinity": return .null
                    case "void":
                        skipWhitespaceAndComments()
                        if pos < chars.count && chars[pos] == "0" {
                            pos += 1
                        }
                        return .null
                    default: return nil
                    }
                }
                return nil
            }
        }

        mutating func parseObject() -> JSONValue? {
            guard pos < chars.count, chars[pos] == "{" else { return nil }
            pos += 1
            var entries: [(String, JSONValue)] = []
            while true {
                skipWhitespaceAndComments()
                guard pos < chars.count else { return nil }
                if chars[pos] == "}" {
                    pos += 1
                    return .orderedObject(OrderedJSONObject(entries: entries))
                }
                let key: String
                if chars[pos] == "\"" || chars[pos] == "'" {
                    guard let parsed = parseString(quote: chars[pos]) else { return nil }
                    key = parsed
                } else if let ident = parseIdentifier() {
                    key = ident
                } else if let num = parseRawNumberKey() {
                    key = num
                } else {
                    return nil
                }
                skipWhitespaceAndComments()
                guard pos < chars.count, chars[pos] == ":" else { return nil }
                pos += 1
                guard let value = parseValue() else { return nil }
                entries.append((key, value))
                skipWhitespaceAndComments()
                if pos < chars.count && chars[pos] == "," {
                    pos += 1
                    continue
                }
                if pos < chars.count && chars[pos] == "}" {
                    pos += 1
                    return .orderedObject(OrderedJSONObject(entries: entries))
                }
                return nil
            }
        }

        mutating func parseArray() -> JSONValue? {
            guard pos < chars.count, chars[pos] == "[" else { return nil }
            pos += 1
            var items: [JSONValue] = []
            while true {
                skipWhitespaceAndComments()
                guard pos < chars.count else { return nil }
                if chars[pos] == "]" {
                    pos += 1
                    return .array(items)
                }
                guard let value = parseValue() else { return nil }
                items.append(value)
                skipWhitespaceAndComments()
                if pos < chars.count && chars[pos] == "," {
                    pos += 1
                    continue
                }
                if pos < chars.count && chars[pos] == "]" {
                    pos += 1
                    return .array(items)
                }
                return nil
            }
        }

        mutating func parseString(quote: UnicodeScalar) -> String? {
            guard pos < chars.count, chars[pos] == quote else { return nil }
            pos += 1
            var result = ""
            while pos < chars.count {
                let ch = chars[pos]
                pos += 1
                if ch == quote {
                    return result
                }
                if ch == "\\" {
                    guard pos < chars.count else { return nil }
                    let esc = chars[pos]
                    pos += 1
                    switch esc {
                    case "\"", "'", "\\", "/":
                        result.unicodeScalars.append(esc)
                    case "b": result.append("\u{08}")
                    case "f": result.append("\u{0C}")
                    case "n": result.append("\n")
                    case "r": result.append("\r")
                    case "t": result.append("\t")
                    case "u":
                        if let code = parseHexCodeUnit(digits: 4) {
                            if (0xD800...0xDBFF).contains(code) {
                                let savedPos = pos
                                if pos + 6 <= chars.count, chars[pos] == "\\", chars[pos + 1] == "u" {
                                    pos += 2
                                    if let low = parseHexCodeUnit(digits: 4), (0xDC00...0xDFFF).contains(low) {
                                        let combined = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                                        if let scalar = UnicodeScalar(combined) {
                                            result.unicodeScalars.append(scalar)
                                        }
                                    } else {
                                        pos = savedPos
                                        result.unicodeScalars.append(UnicodeScalar(0xFFFD)!)
                                    }
                                } else {
                                    result.unicodeScalars.append(UnicodeScalar(0xFFFD)!)
                                }
                            } else if (0xDC00...0xDFFF).contains(code) {
                                result.unicodeScalars.append(UnicodeScalar(0xFFFD)!)
                            } else if let scalar = UnicodeScalar(code) {
                                result.unicodeScalars.append(scalar)
                            }
                        }
                    case "x":
                        if let code = parseHexCodeUnit(digits: 2), let scalar = UnicodeScalar(code) {
                            result.unicodeScalars.append(scalar)
                        }
                    default:
                        result.unicodeScalars.append(esc)
                    }
                } else {
                    result.unicodeScalars.append(ch)
                }
            }
            return nil
        }

        mutating func parseHexCodeUnit(digits: Int) -> UInt32? {
            guard pos + digits <= chars.count else { return nil }
            var hex = ""
            hex.reserveCapacity(digits)
            for i in 0..<digits {
                let c = chars[pos + i]
                let isHex = (c >= "0" && c <= "9") || (c >= "a" && c <= "f") || (c >= "A" && c <= "F")
                guard isHex else { return nil }
                hex.unicodeScalars.append(c)
            }
            guard let code = UInt32(hex, radix: 16) else {
                return nil
            }
            pos += digits
            return code
        }

        mutating func parseNumber() -> JSONValue? {
            let start = pos
            if chars[pos] == "-" || chars[pos] == "+" { pos += 1 }
            var isFloat = false
            while pos < chars.count {
                let c = chars[pos]
                if c >= "0" && c <= "9" {
                    pos += 1
                } else if c == "." || c == "e" || c == "E" {
                    isFloat = true
                    pos += 1
                    if (c == "e" || c == "E") && pos < chars.count && (chars[pos] == "+" || chars[pos] == "-") {
                        pos += 1
                    }
                } else {
                    break
                }
            }
            guard pos > start else { return nil }
            let raw = String(String.UnicodeScalarView(chars[start..<pos]))
            if !isFloat, let intVal = Int64(raw) {
                return .int(intVal)
            }
            if let dblVal = Double(raw) {
                return .double(dblVal)
            }
            return nil
        }

        mutating func parseIdentifier() -> String? {
            guard pos < chars.count else { return nil }
            let first = chars[pos]
            guard isIdentStart(first) else { return nil }
            let start = pos
            pos += 1
            while pos < chars.count && isIdentPart(chars[pos]) {
                pos += 1
            }
            return String(String.UnicodeScalarView(chars[start..<pos]))
        }

        mutating func parseRawNumberKey() -> String? {
            let start = pos
            while pos < chars.count && chars[pos] >= "0" && chars[pos] <= "9" {
                pos += 1
            }
            guard pos > start else { return nil }
            return String(String.UnicodeScalarView(chars[start..<pos]))
        }

        func isIdentStart(_ c: UnicodeScalar) -> Bool {
            (c >= "a" && c <= "z") || (c >= "A" && c <= "Z") || c == "_" || c == "$"
        }

        func isIdentPart(_ c: UnicodeScalar) -> Bool {
            isIdentStart(c) || (c >= "0" && c <= "9")
        }
    }
}
