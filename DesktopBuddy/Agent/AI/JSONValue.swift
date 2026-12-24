import Foundation

/// A JSON value of any shape. Used for tool schemas, tool inputs and provider payloads,
/// so the agent never depends on one provider's types.
enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else { self = .object(try container.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value):
            if value.rounded() == value, abs(value) < 1e15 { try container.encode(Int64(value)) }
            else { try container.encode(value) }
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    // MARK: Access

    subscript(key: String) -> JSONValue? {
        if case .object(let dict) = self { return dict[key] }
        return nil
    }

    var stringValue: String? {
        switch self {
        case .string(let s): s
        case .number(let n): Int64(exactly: n).map(String.init) ?? String(n)
        case .bool(let b): String(b)
        default: nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case .number(let n): n
        case .string(let s): Double(s)
        default: nil
        }
    }

    /// Nil for numbers no Int can hold. They come from AI models and web pages, so any value is possible.
    var intValue: Int? { doubleValue.flatMap { Int(exactly: $0.rounded(.towardZero)) } }

    var boolValue: Bool? {
        switch self {
        case .bool(let b): b
        case .string(let s): ["true", "yes", "1"].contains(s.lowercased())
        default: nil
        }
    }

    var arrayValue: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    // MARK: Conversion

    /// Compact JSON text, keys sorted so the output is stable.
    var jsonString: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self) else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }

    static func parse(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    static func parse(_ data: Data) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: data)
    }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
                     ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(integerLiteral value: Int) { self = .number(Double(value)) }
    init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { $1 }))
    }
    init(nilLiteral: ()) { self = .null }
}

/// Small helpers for writing JSON Schemas for tools.
enum Schema {
    static func object(_ properties: [String: JSONValue], required: [String]) -> JSONValue {
        ["type": "object", "properties": .object(properties),
         "required": .array(required.map { .string($0) }), "additionalProperties": false]
    }
    static func string(_ description: String) -> JSONValue { ["type": "string", "description": .string(description)] }
    static func integer(_ description: String) -> JSONValue { ["type": "integer", "description": .string(description)] }
    static func boolean(_ description: String) -> JSONValue { ["type": "boolean", "description": .string(description)] }
    static func enumeration(_ values: [String], _ description: String) -> JSONValue {
        ["type": "string", "enum": .array(values.map { .string($0) }), "description": .string(description)]
    }
    static func array(_ items: JSONValue, _ description: String) -> JSONValue {
        ["type": "array", "items": items, "description": .string(description)]
    }
}

extension JSONValue {
    /// Small models sometimes send a list or object as a string holding JSON (`"blocks": "[{...}]"`). Where the
    /// schema expects a list or object and the string parses as one, use the parsed value; nested values are
    /// handled the same way. Anything else is left exactly as sent, so the tool's own checks still apply.
    func coerced(to schema: JSONValue) -> JSONValue {
        let type = schema["type"]?.stringValue
        var value = self
        if case .string(let text) = self, type == "array" || type == "object" {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let parsed = try? JSONDecoder().decode(JSONValue.self, from: Data(trimmed.utf8)) {
                if type == "array", parsed.arrayValue != nil { value = parsed }
                if type == "object", parsed.objectValue != nil { value = parsed }
            }
        }
        switch value {
        case .array(let items):
            guard let itemSchema = schema["items"] else { return value }
            return .array(items.map { $0.coerced(to: itemSchema) })
        case .object(let fields):
            guard let properties = schema["properties"]?.objectValue else { return value }
            return .object(fields.reduce(into: [:]) { out, pair in
                out[pair.key] = properties[pair.key].map { pair.value.coerced(to: $0) } ?? pair.value
            })
        default:
            return value
        }
    }
}
