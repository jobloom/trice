import Foundation

/// A parsed JSON document. YouTube's answers mix numbers and numeric strings and change shape
/// often, so they are read by path instead of through fixed `Decodable` models.
enum JSONValue: Sendable, Equatable, Decodable {
    case object([String: JSONValue])
    case array([JSONValue])
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    init(data: Data) throws {
        self = try JSONDecoder().decode(JSONValue.self, from: data)
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    subscript(key: String) -> JSONValue? {
        if case let .object(members) = self { return members[key] }
        return nil
    }

    subscript(index: Int) -> JSONValue? {
        if case let .array(items) = self, items.indices.contains(index) { return items[index] }
        return nil
    }

    var string: String? {
        if case let .string(value) = self { return value }
        return nil
    }

    var array: [JSONValue]? {
        if case let .array(items) = self { return items }
        return nil
    }

    var object: [String: JSONValue]? {
        if case let .object(members) = self { return members }
        return nil
    }

    var bool: Bool? {
        if case let .bool(value) = self { return value }
        if case let .string(text) = self { return text == "true" ? true : text == "false" ? false : nil }
        return nil
    }

    /// A number, or a string holding one, as YouTube sends sizes and durations.
    var double: Double? {
        switch self {
        case let .number(value): value.isFinite ? value : nil
        case let .string(text): Double(text).flatMap { $0.isFinite ? $0 : nil }
        default: nil
        }
    }

    var int64: Int64? {
        if case let .string(text) = self, let value = Int64(text) { return value }
        guard let value = double, value >= Double(Int64.min), value < Double(Int64.max) else { return nil }
        return Int64(value)
    }

    var int: Int? { int64.flatMap { Int(exactly: $0) } }

    /// Display text, which YouTube sends as a string, `{simpleText}` or `{runs: [{text}]}`.
    var text: String? {
        if let string { return string }
        if let simple = self["simpleText"]?.string { return simple }
        if let runs = self["runs"]?.array {
            let joined = runs.compactMap { $0["text"]?.string }.joined()
            return joined.isEmpty ? nil : joined
        }
        return nil
    }
}
