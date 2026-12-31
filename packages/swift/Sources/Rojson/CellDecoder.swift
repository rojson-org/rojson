import Foundation

final class DecodingSession {
    let userInfo: [CodingUserInfoKey: Any]

    init(userInfo: [CodingUserInfoKey: Any]) {
        self.userInfo = userInfo
    }
}

struct CellDecoder: Decoder {
    let cell: Cell
    let path: CodingPath?
    let session: DecodingSession
    private(set) var target: Any.Type = Any.self

    init(cell: Cell, path: CodingPath?, session: DecodingSession) {
        self.cell = cell
        self.path = path
        self.session = session
    }

    var userInfo: [CodingUserInfoKey: Any] { session.userInfo }
    var codingPath: [CodingKey] { CodingPath.keys(path) }

    func container<Key: CodingKey>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> {
        guard let record = cell.column.record(at: cell.row) else {
            throw mismatch([String: Any].self)
        }
        return KeyedDecodingContainer(RecordContainer<Key>(record: record, decoder: self))
    }

    func unkeyedContainer() throws -> UnkeyedDecodingContainer {
        guard let (items, range) = cell.column.items(at: cell.row) else { throw mismatch([Any].self) }
        return ItemsContainer(items: items, range: range, decoder: self)
    }

    func singleValueContainer() throws -> SingleValueDecodingContainer {
        self
    }

    func mismatch(_ type: Any.Type) -> Error {
        let context = DecodingError.Context(
            codingPath: codingPath, debugDescription: "Expected \(type) but found \(cell.kindName)"
        )
        return cell.isNull ? DecodingError.valueNotFound(type, context) : DecodingError.typeMismatch(type, context)
    }

    func corrupted(_ description: String) -> Error {
        DecodingError.dataCorrupted(.init(codingPath: codingPath, debugDescription: description))
    }
}

extension Cell {
    var isNull: Bool { column.isNull(at: row) }

    var kindName: String {
        if isNull { return "null" }
        if column.items(at: row) != nil { return "a list" }
        if column.record(at: row) != nil { return "an object" }
        switch value {
        case .bool: return "a Boolean"
        case .integer, .bigInteger: return "an integer"
        case .double: return "a floating-point number"
        case .string: return "text"
        case .bytes: return "bytes"
        default: return "another type"
        }
    }
}

extension CellDecoder {
    func integer<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
        if let value = cell.column.integer(at: cell.row) {
            guard let result = T(exactly: value) else { throw corrupted("\(value) does not fit in \(type)") }
            return result
        }
        if let value = cell.column.double(at: cell.row) {
            guard let result = T(exactly: value) else { throw corrupted("\(value) does not fit in \(type)") }
            return result
        }
        if let value = cell.column.bigInteger(at: cell.row) {
            guard value.description.utf8.count <= 40, let result = T(value.description) else { throw corrupted("The integer does not fit in \(type)") }
            return result
        }
        throw mismatch(type)
    }

    func double() throws -> Double {
        if let value = cell.column.double(at: cell.row) { return value }
        guard let value = cell.column.integer(at: cell.row) else { throw mismatch(Double.self) }
        guard let result = Double(exactly: value) else {
            throw corrupted("\(value) would lose precision as Double")
        }
        return result
    }

    func string() throws -> String {
        guard let value = cell.column.string(at: cell.row) else { throw mismatch(String.self) }
        return value
    }

    func bool() throws -> Bool {
        guard let value = cell.column.bool(at: cell.row) else { throw mismatch(Bool.self) }
        return value
    }

    func unbox<T: Decodable>(_ type: T.Type) throws -> T {
        if type == String.self, let result = identity(try string(), as: type) { return result }
        if type == Int.self, let result = identity(try integer(Int.self), as: type) { return result }
        if type == Double.self, let result = identity(try double(), as: type) { return result }
        if type == Date.self, let result = identity(try date(), as: type) { return result }
        if type == Data.self, let result = identity(try data(), as: type) { return result }
        if type == UUID.self, let result = identity(try uuid(), as: type) { return result }
        if type == URL.self, let result = identity(try url(), as: type) { return result }
        if type == Decimal.self, let result = identity(try decimal(), as: type) { return result }
        if type == RojsonValue.self, let result = identity(cell.value, as: type) { return result }
        if type == RojsonBigInt.self, let result = identity(try bigInteger(), as: type) { return result }
        var decoder = self
        decoder.target = type
        return try T(from: decoder)
    }

    private func date() throws -> Date {
        if let value = cell.column.date(at: cell.row) { return value }
        guard let value = Calendar8601.date(from: try string()) else {
            throw corrupted("Expected a date with time and time zone in ISO 8601")
        }
        return value
    }

    private func data() throws -> Data {
        guard let value = cell.column.data(at: cell.row) else { throw mismatch(Data.self) }
        return value
    }

    private func uuid() throws -> UUID {
        let text = try string()
        guard text.utf8.count == 36, let value = UUID(uuidString: text) else { throw corrupted("Expected a UUID") }
        return value
    }

    private func url() throws -> URL {
        if let value = cell.column.url(at: cell.row) { return value }
        _ = try string()
        throw corrupted("Expected a URL")
    }

    private func decimal() throws -> Decimal {
        if let value = cell.column.integer(at: cell.row) { return Decimal(value) }
        if let value = cell.column.bigInteger(at: cell.row) {
            let digits = value.description
            guard digits.utf8.count <= 39, let result = Decimal(string: digits), "\(result)" == digits else {
                throw corrupted("The integer would lose precision as Decimal")
            }
            return result
        }
        let value = try double()
        guard value.isFinite, let result = Decimal(string: "\(value)") else {
            throw corrupted("\(value) has no representation as Decimal")
        }
        return result
    }

    private func bigInteger() throws -> RojsonBigInt {
        if let value = cell.column.integer(at: cell.row) { return RojsonBigInt(value) }
        guard let value = cell.column.bigInteger(at: cell.row) else { throw mismatch(RojsonBigInt.self) }
        return value
    }
}

extension CellDecoder: SingleValueDecodingContainer {
    func decodeNil() -> Bool { cell.isNull }
    func decode(_ type: Bool.Type) throws -> Bool { try bool() }
    func decode(_ type: String.Type) throws -> String { try string() }
    func decode(_ type: Double.Type) throws -> Double { try double() }
    func decode(_ type: Float.Type) throws -> Float { try float() }
    func decode(_ type: Int.Type) throws -> Int { try integer(type) }
    func decode(_ type: Int8.Type) throws -> Int8 { try integer(type) }
    func decode(_ type: Int16.Type) throws -> Int16 { try integer(type) }
    func decode(_ type: Int32.Type) throws -> Int32 { try integer(type) }
    func decode(_ type: Int64.Type) throws -> Int64 { try integer(type) }
    func decode(_ type: UInt.Type) throws -> UInt { try integer(type) }
    func decode(_ type: UInt8.Type) throws -> UInt8 { try integer(type) }
    func decode(_ type: UInt16.Type) throws -> UInt16 { try integer(type) }
    func decode(_ type: UInt32.Type) throws -> UInt32 { try integer(type) }
    func decode(_ type: UInt64.Type) throws -> UInt64 { try integer(type) }
    func decode<T: Decodable>(_ type: T.Type) throws -> T { try unbox(type) }

    func float() throws -> Float {
        let value = try double()
        let result = Float(value)
        guard result.isFinite || !value.isFinite else { throw corrupted("\(value) does not fit in Float") }
        return result
    }
}

private protocol IntegerKeyed {}

extension Dictionary: IntegerKeyed where Key == Int {}

private final class RecordContainer<Key: CodingKey>: KeyedDecodingContainerProtocol {
    private let record: Record
    private let decoder: CellDecoder

    init(record: Record, decoder: CellDecoder) {
        self.record = record
        self.decoder = decoder
    }

    var codingPath: [CodingKey] { decoder.codingPath }

    var allKeys: [Key] {
        let keys = record.names.compactMap { Key(stringValue: $0) }
        if keys.count > 1, hasSharedKeys(keys) { record.hasSharedKeys = true }
        return keys
    }

    private func hasSharedKeys(_ keys: [Key]) -> Bool {
        if decoder.target is IntegerKeyed.Type {
            let numbers = keys.compactMap(\.intValue)
            return Set(numbers).count < numbers.count
        }
        guard keys.contains(where: { !$0.stringValue.utf8.allSatisfy { $0 < 0x80 } }) else { return false }
        return Set(keys.map(\.stringValue)).count < keys.count
    }

    func contains(_ key: Key) -> Bool { record.field(key.stringValue) != nil }

    private func cell(_ key: CodingKey) throws -> Cell {
        guard !record.hasSharedKeys else {
            throw decoder.corrupted("Different field names stand for the same key")
        }
        guard let cell = record.field(key.stringValue) else {
            throw DecodingError.keyNotFound(key, .init(
                codingPath: codingPath, debugDescription: "The object has no field \"\(key.stringValue)\""
            ))
        }
        return cell
    }

    private func value(_ key: CodingKey) throws -> CellDecoder {
        nested(try cell(key), key)
    }

    private func nested(_ cell: Cell, _ key: CodingKey) -> CellDecoder {
        CellDecoder(cell: cell, path: CodingPath(decoder.path, key), session: decoder.session)
    }

    private func present(_ key: Key) -> Cell? {
        guard let cell = record.field(key.stringValue), !cell.isNull else { return nil }
        return cell
    }

    private func bool(_ cell: Cell, _ key: Key) throws -> Bool {
        try cell.column.bool(at: cell.row) ?? nested(cell, key).bool()
    }

    private func string(_ cell: Cell, _ key: Key) throws -> String {
        try cell.column.string(at: cell.row) ?? nested(cell, key).string()
    }

    private func double(_ cell: Cell, _ key: Key) throws -> Double {
        try cell.column.double(at: cell.row) ?? nested(cell, key).double()
    }

    private func integer(_ cell: Cell, _ key: Key) throws -> Int {
        if let value = cell.column.integer(at: cell.row), let result = Int(exactly: value) { return result }
        return try nested(cell, key).integer(Int.self)
    }

    func decodeNil(forKey key: Key) throws -> Bool { try cell(key).isNull }
    func decode(_ type: Bool.Type, forKey key: Key) throws -> Bool { try bool(try cell(key), key) }
    func decode(_ type: String.Type, forKey key: Key) throws -> String { try string(try cell(key), key) }
    func decode(_ type: Double.Type, forKey key: Key) throws -> Double { try double(try cell(key), key) }
    func decode(_ type: Float.Type, forKey key: Key) throws -> Float { try value(key).float() }
    func decode(_ type: Int.Type, forKey key: Key) throws -> Int { try integer(try cell(key), key) }
    func decode(_ type: Int8.Type, forKey key: Key) throws -> Int8 { try value(key).integer(type) }
    func decode(_ type: Int16.Type, forKey key: Key) throws -> Int16 { try value(key).integer(type) }
    func decode(_ type: Int32.Type, forKey key: Key) throws -> Int32 { try value(key).integer(type) }
    func decode(_ type: Int64.Type, forKey key: Key) throws -> Int64 { try value(key).integer(type) }
    func decode(_ type: UInt.Type, forKey key: Key) throws -> UInt { try value(key).integer(type) }
    func decode(_ type: UInt8.Type, forKey key: Key) throws -> UInt8 { try value(key).integer(type) }
    func decode(_ type: UInt16.Type, forKey key: Key) throws -> UInt16 { try value(key).integer(type) }
    func decode(_ type: UInt32.Type, forKey key: Key) throws -> UInt32 { try value(key).integer(type) }
    func decode(_ type: UInt64.Type, forKey key: Key) throws -> UInt64 { try value(key).integer(type) }
    func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T { try value(key).unbox(type) }

    func decodeIfPresent(_ type: Bool.Type, forKey key: Key) throws -> Bool? { try present(key).map { try bool($0, key) } }
    func decodeIfPresent(_ type: String.Type, forKey key: Key) throws -> String? {
        try present(key).map { try string($0, key) }
    }

    func decodeIfPresent(_ type: Double.Type, forKey key: Key) throws -> Double? {
        try present(key).map { try double($0, key) }
    }

    func decodeIfPresent(_ type: Int.Type, forKey key: Key) throws -> Int? {
        try present(key).map { try integer($0, key) }
    }

    func decodeIfPresent<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T? {
        try present(key).map { try nested($0, key).unbox(type) }
    }

    func nestedContainer<NestedKey: CodingKey>(
        keyedBy type: NestedKey.Type, forKey key: Key
    ) throws -> KeyedDecodingContainer<NestedKey> {
        try value(key).container(keyedBy: type)
    }

    func nestedUnkeyedContainer(forKey key: Key) throws -> UnkeyedDecodingContainer {
        try value(key).unkeyedContainer()
    }

    func superDecoder() throws -> Decoder { try value(AnyKey("super")) }
    func superDecoder(forKey key: Key) throws -> Decoder { try value(key) }
}

private struct ItemsContainer: UnkeyedDecodingContainer {
    let items: Column
    let range: Range<Int>
    let decoder: CellDecoder
    private(set) var currentIndex = 0

    init(items: Column, range: Range<Int>, decoder: CellDecoder) {
        self.items = items
        self.range = range
        self.decoder = decoder
    }

    var codingPath: [CodingKey] { decoder.codingPath }
    var count: Int? { range.count }
    var isAtEnd: Bool { currentIndex >= range.count }

    private func current(_ type: Any.Type) throws -> CellDecoder {
        guard !isAtEnd else {
            throw DecodingError.valueNotFound(type, .init(
                codingPath: codingPath, debugDescription: "The list has only \(range.count) items"
            ))
        }
        return CellDecoder(
            cell: items.resolve(range.lowerBound + currentIndex),
            path: CodingPath(decoder.path, AnyKey(index: currentIndex)),
            session: decoder.session
        )
    }

    private mutating func advance<T>(_ read: (CellDecoder) throws -> T) throws -> T {
        let value = try read(try current(T.self))
        currentIndex += 1
        return value
    }

    mutating func decodeNil() throws -> Bool {
        guard try current(Any?.self).cell.isNull else { return false }
        currentIndex += 1
        return true
    }

    mutating func decode(_ type: Bool.Type) throws -> Bool { try advance { try $0.bool() } }
    mutating func decode(_ type: String.Type) throws -> String { try advance { try $0.string() } }
    mutating func decode(_ type: Double.Type) throws -> Double { try advance { try $0.double() } }
    mutating func decode(_ type: Float.Type) throws -> Float { try advance { try $0.float() } }
    mutating func decode(_ type: Int.Type) throws -> Int { try advance { try $0.integer(type) } }
    mutating func decode(_ type: Int8.Type) throws -> Int8 { try advance { try $0.integer(type) } }
    mutating func decode(_ type: Int16.Type) throws -> Int16 { try advance { try $0.integer(type) } }
    mutating func decode(_ type: Int32.Type) throws -> Int32 { try advance { try $0.integer(type) } }
    mutating func decode(_ type: Int64.Type) throws -> Int64 { try advance { try $0.integer(type) } }
    mutating func decode(_ type: UInt.Type) throws -> UInt { try advance { try $0.integer(type) } }
    mutating func decode(_ type: UInt8.Type) throws -> UInt8 { try advance { try $0.integer(type) } }
    mutating func decode(_ type: UInt16.Type) throws -> UInt16 { try advance { try $0.integer(type) } }
    mutating func decode(_ type: UInt32.Type) throws -> UInt32 { try advance { try $0.integer(type) } }
    mutating func decode(_ type: UInt64.Type) throws -> UInt64 { try advance { try $0.integer(type) } }
    mutating func decode<T: Decodable>(_ type: T.Type) throws -> T { try advance { try $0.unbox(type) } }

    mutating func nestedContainer<NestedKey: CodingKey>(
        keyedBy type: NestedKey.Type
    ) throws -> KeyedDecodingContainer<NestedKey> {
        try advance { try $0.container(keyedBy: type) }
    }

    mutating func nestedUnkeyedContainer() throws -> UnkeyedDecodingContainer {
        try advance { try $0.unkeyedContainer() }
    }

    mutating func superDecoder() throws -> Decoder { try advance { $0 } }
}
