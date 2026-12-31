import Foundation

/// Any value of the ROJSON data model, for data without a Swift type of its own.
public enum RojsonValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case integer(Int64)
    /// An integer that does not fit in 64 bits.
    case bigInteger(RojsonBigInt)
    case double(Double)
    case string(String)
    case bytes(Data)
    case array([RojsonValue])
    case object(RojsonObject)
}

extension RojsonValue {
    /// Whether the value is null.
    public var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    /// The value as a Boolean, or `nil` if it is of another type.
    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    /// The value as an integer, or `nil` if it is of another type or does not fit.
    public var intValue: Int? {
        if case .integer(let value) = self { return Int(exactly: value) }
        return nil
    }

    /// The value as a floating-point number, or `nil` if it is not a number or would lose precision.
    public var doubleValue: Double? {
        switch self {
        case .double(let value): return value
        case .integer(let value): return Double(exactly: value)
        default: return nil
        }
    }

    /// The value as text, or `nil` if it is of another type.
    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    /// The value as bytes, or `nil` if it is of another type.
    public var dataValue: Data? {
        if case .bytes(let value) = self { return value }
        return nil
    }

    /// The items of a list, or `nil` if the value is of another type.
    public var arrayValue: [RojsonValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    /// The fields of an object, or `nil` if the value is of another type.
    public var objectValue: RojsonObject? {
        if case .object(let value) = self { return value }
        return nil
    }

    /// The field of an object, or `nil` if the value is not an object or does not have the field.
    public subscript(name: String) -> RojsonValue? {
        objectValue?[name]
    }

    /// The item of a list, or `nil` if the value is not a list or the position does not exist.
    public subscript(index: Int) -> RojsonValue? {
        guard let items = arrayValue, items.indices.contains(index) else { return nil }
        return items[index]
    }
}

extension RojsonValue: ExpressibleByNilLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByFloatLiteral, ExpressibleByStringLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(nilLiteral: ()) {
        self = .null
    }

    public init(booleanLiteral value: Bool) {
        self = .bool(value)
    }

    public init(integerLiteral value: Int64) {
        self = .integer(value)
    }

    public init(floatLiteral value: Double) {
        self = .double(value)
    }

    public init(stringLiteral value: String) {
        self = .string(value)
    }

    public init(arrayLiteral elements: RojsonValue...) {
        self = .array(elements)
    }

    public init(dictionaryLiteral elements: (String, RojsonValue)...) {
        self = .object(RojsonObject(elements))
    }
}

extension RojsonValue: Codable {
    public init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: AnyKey.self) {
            var object = RojsonObject()
            for key in container.allKeys {
                object[key.stringValue] = try container.decode(RojsonValue.self, forKey: key)
            }
            self = .object(object)
            return
        }
        if var container = try? decoder.unkeyedContainer() {
            var items: [RojsonValue] = []
            while !container.isAtEnd {
                items.append(try container.decode(RojsonValue.self))
            }
            self = .array(items)
            return
        }
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .integer(value)
        } else if let value = try? container.decode(UInt64.self) {
            self = .bigInteger(RojsonBigInt(value))
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else {
            self = .string(try container.decode(String.self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .array(let items):
            var container = encoder.unkeyedContainer()
            for item in items {
                try container.encode(item)
            }
        case .object(let object):
            var container = encoder.container(keyedBy: AnyKey.self)
            for (name, value) in object {
                try container.encode(value, forKey: AnyKey(name))
            }
        default:
            var container = encoder.singleValueContainer()
            switch self {
            case .bool(let value): try container.encode(value)
            case .integer(let value): try container.encode(value)
            case .bigInteger(let value): try container.encode(value)
            case .double(let value): try container.encode(value)
            case .string(let value): try container.encode(value)
            case .bytes(let value): try container.encode(value)
            default: try container.encodeNil()
            }
        }
    }
}

struct AnyKey: CodingKey {
    private let name: String?
    let intValue: Int?

    init(_ name: String) {
        self.name = name
        intValue = nil
    }

    init(index: Int) {
        name = nil
        intValue = index
    }

    init?(stringValue: String) {
        self.init(stringValue)
    }

    init?(intValue: Int) {
        name = String(intValue)
        self.intValue = intValue
    }

    var stringValue: String { name ?? "Index \(intValue ?? 0)" }
}
