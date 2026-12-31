/// An integer of any size, up to 4300 characters, kept as decimal digits.
public struct RojsonBigInt: Hashable, Sendable, LosslessStringConvertible {
    /// The integer in decimal, without leading zeros.
    public let description: String

    /// Creates an integer from decimal digits, or returns `nil` if the text is not a canonical integer.
    public init?(_ description: String) {
        guard Self.isCanonical(Array(description.utf8)) else { return nil }
        self.description = description
    }

    /// Creates an integer from any Swift integer.
    public init<T: BinaryInteger>(_ value: T) {
        description = String(value)
    }

    init(canonical description: String) {
        self.description = description
    }

    static func isCanonical<Bytes: Collection>(_ digits: Bytes) -> Bool where Bytes.Element == UInt8 {
        guard let first = digits.first, digits.count <= Format.maxDigits else { return false }
        if first == 0x30 { return digits.count == 1 }
        let magnitude = first == 0x2d ? digits.dropFirst() : digits[...]
        guard let lead = magnitude.first, lead != 0x30 else { return false }
        return magnitude.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
    }
}

extension RojsonBigInt: ExpressibleByIntegerLiteral {
    public init(integerLiteral value: Int64) {
        self.init(value)
    }
}

extension RojsonBigInt: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Int64.self) {
            self.init(value)
        } else if let value = try? container.decode(UInt64.self) {
            self.init(value)
        } else if let value = Self(try container.decode(String.self)) {
            self = value
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Expected an integer")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        if let value = Int64(description) {
            try container.encode(value)
        } else if let value = UInt64(description) {
            try container.encode(value)
        } else {
            try container.encode(description)
        }
    }
}
