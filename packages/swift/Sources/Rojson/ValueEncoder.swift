import Foundation

final class ValueEncoder: Encoder {
    private enum State {
        case empty
        case single
        case keyed(ObjectBuilder)
        case unkeyed(ListBuilder)
    }

    private enum Pending {
        case field(CodingKey, ValueEncoder)
        case item(ValueEncoder)
    }

    let userInfo: [CodingUserInfoKey: Any]
    fileprivate let depth: Int
    private let builder: ColumnBuilder
    private let path: CodingPath?
    private var state = State.empty
    private var pending: [Pending] = []
    private var failure: Error?
    private var isFinished = false

    private init(_ builder: ColumnBuilder, _ path: CodingPath?, _ depth: Int, _ userInfo: [CodingUserInfoKey: Any]) {
        self.builder = builder
        self.path = path
        self.depth = depth
        self.userInfo = userInfo
    }

    var codingPath: [CodingKey] { CodingPath.keys(path) }

    static func encode<T: Encodable>(
        _ value: T, into builder: ColumnBuilder, path: CodingPath?, depth: Int, userInfo: [CodingUserInfoKey: Any]
    ) throws {
        guard depth <= Format.maxDepth else { throw RojsonError.tooDeep }
        if let text = identity(value, as: String.self) { return builder.append(text) }
        if let number = identity(value, as: Int.self) { return builder.append(Int64(number)) }
        if let number = identity(value, as: Double.self) { return builder.append(number) }
        if let data = identity(value, as: Data.self) { return builder.append(data) }
        if let id = identity(value, as: UUID.self) { return builder.append(id.uuidString.lowercased()) }
        if let url = identity(value, as: URL.self) { return builder.append(url.absoluteString) }
        if let number = identity(value, as: RojsonBigInt.self) { return try builder.append(number) }
        try builder.restoring {
            if let date = identity(value, as: Date.self) {
                guard let text = Calendar8601.text(for: date) else {
                    throw invalid(value, path, "The year must be between 0 and 9999")
                }
                builder.append(text)
            } else if let decimal = identity(value, as: Decimal.self) {
                try append(decimal, to: builder, path)
            } else if let untyped = identity(value, as: RojsonValue.self) {
                try builder.append(untyped, depth: depth)
            } else {
                let encoder = ValueEncoder(builder, path, depth, userInfo)
                try value.encode(to: encoder)
                try encoder.finish()
            }
        }
    }

    private static func append(_ value: Decimal, to builder: ColumnBuilder, _ path: CodingPath?) throws {
        let text = "\(value)"
        if let integer = RojsonBigInt(text) { return try builder.append(integer) }
        guard let number = Double(text), number.isFinite || value.isNaN, value.isNaN || Decimal(string: "\(number)") == value
        else { throw invalid(value, path, "The number has more digits than Double keeps, encode it as text") }
        builder.append(number)
    }

    private static func invalid(_ value: Any, _ path: CodingPath?, _ description: String) -> Error {
        EncodingError.invalidValue(value, .init(codingPath: CodingPath.keys(path), debugDescription: description))
    }

    private func finish() throws {
        guard !isFinished else { return }
        isFinished = true
        if let failure { throw failure }
        if case .empty = state { _ = builder.beginObject() }
        for entry in pending {
            switch (entry, state) {
            case (.field(let key, let encoder), .keyed(let object)):
                let value = try encoder.finishedValue()
                let field = prepare(key, in: object)
                try object.fields[field].values.append(value, depth: depth + 1)
                object.register(field)
            case (.item(let encoder), .unkeyed(let list)):
                try list.items.append(try encoder.finishedValue(), depth: depth + 1)
                list.lengths[list.lengths.count - 1] += 1
            default: break
            }
        }
    }

    private func finishedValue() throws -> RojsonValue {
        try finish()
        return ValueCursor(builder).next()
    }

    private func detached(_ key: CodingKey) -> ValueEncoder {
        ValueEncoder(ColumnBuilder(), CodingPath(path, key), depth + 1, userInfo)
    }

    private func misuse(_ description: String) -> Error {
        Self.invalid(description, path, description)
    }

    private func check() throws {
        if isFinished { throw misuse("The container was used after its value was encoded") }
    }

    private func prepare(_ key: CodingKey, in object: ObjectBuilder) -> Int {
        let field = object.position(of: key.stringValue)
        if object.hasField(field) { object.remove(field) }
        return field
    }

    private func object() throws -> ObjectBuilder {
        try check()
        guard case .keyed(let object) = state else { throw failure ?? misuse("The value is not an object") }
        return object
    }

    private func list() throws -> ListBuilder {
        try check()
        guard case .unkeyed(let list) = state else { throw failure ?? misuse("The value is not a list") }
        return list
    }

    func container<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedEncodingContainer<Key> {
        switch state {
        case .keyed: break
        case .empty: state = .keyed(builder.beginObject())
        default: failure = misuse("The value was encoded in two different kinds of container")
        }
        return KeyedEncodingContainer(FieldsContainer<Key>(encoder: self))
    }

    func unkeyedContainer() -> UnkeyedEncodingContainer {
        switch state {
        case .unkeyed: break
        case .empty: state = .unkeyed(builder.beginList())
        default: failure = misuse("The value was encoded in two different kinds of container")
        }
        return ItemsContainer(encoder: self)
    }

    func singleValueContainer() -> SingleValueEncodingContainer {
        ValueContainer(encoder: self)
    }

    fileprivate func field(_ key: CodingKey) throws -> ColumnBuilder {
        let object = try object()
        let field = prepare(key, in: object)
        object.register(field)
        return object.fields[field].values
    }

    fileprivate func field<T: Encodable>(_ key: CodingKey, _ value: T) throws {
        let object = try object()
        let field = prepare(key, in: object)
        try Self.encode(
            value, into: object.fields[field].values, path: CodingPath(path, key), depth: depth + 1, userInfo: userInfo
        )
        object.register(field)
    }

    fileprivate func pendingField(_ key: CodingKey) -> ValueEncoder {
        let encoder = detached(key)
        if depth >= Format.maxDepth { failure = RojsonError.tooDeep }
        if isFinished { encoder.isFinished = true }
        pending.append(.field(key, encoder))
        return encoder
    }

    fileprivate var itemCount: Int {
        guard case .unkeyed(let list) = state else { return 0 }
        return (list.lengths.last ?? 0) + pending.count
    }

    fileprivate func item() throws -> ColumnBuilder {
        let list = try list()
        guard pending.isEmpty else {
            let encoder = pendingItem()
            encoder.state = .single
            return encoder.builder
        }
        list.lengths[list.lengths.count - 1] += 1
        return list.items
    }

    fileprivate func item<T: Encodable>(_ value: T) throws {
        let list = try list()
        let itemPath = CodingPath(path, AnyKey(index: itemCount))
        guard pending.isEmpty else {
            let encoder = detached(AnyKey(index: itemCount))
            try Self.encode(value, into: encoder.builder, path: itemPath, depth: depth + 1, userInfo: userInfo)
            encoder.state = .single
            return pending.append(.item(encoder))
        }
        try Self.encode(value, into: list.items, path: itemPath, depth: depth + 1, userInfo: userInfo)
        list.lengths[list.lengths.count - 1] += 1
    }

    fileprivate func pendingItem() -> ValueEncoder {
        let encoder = detached(AnyKey(index: itemCount))
        if depth >= Format.maxDepth { failure = RojsonError.tooDeep }
        if isFinished { encoder.isFinished = true }
        pending.append(.item(encoder))
        return encoder
    }

    fileprivate func single(_ write: (ColumnBuilder) throws -> Void) throws {
        try check()
        guard case .empty = state else { throw misuse("The value was encoded twice") }
        try write(builder)
        state = .single
    }

    fileprivate func single<T: Encodable>(_ value: T) throws {
        try single { try Self.encode(value, into: $0, path: path, depth: depth, userInfo: userInfo) }
    }
}

extension ColumnBuilder {
    fileprivate func append<T: FixedWidthInteger>(integer value: T) throws {
        if let small = Int64(exactly: value) {
            append(small)
        } else {
            try append(RojsonBigInt(value))
        }
    }

    fileprivate func append(float value: Float) {
        append(Double(value))
    }
}

private struct FieldsContainer<Key: CodingKey>: KeyedEncodingContainerProtocol {
    let encoder: ValueEncoder

    var codingPath: [CodingKey] { encoder.codingPath }

    func encodeNil(forKey key: Key) throws { try encoder.field(key).appendNull() }
    func encode(_ value: Bool, forKey key: Key) throws { try encoder.field(key).append(value) }
    func encode(_ value: String, forKey key: Key) throws { try encoder.field(key).append(value) }
    func encode(_ value: Double, forKey key: Key) throws { try encoder.field(key).append(value) }
    func encode(_ value: Float, forKey key: Key) throws { try encoder.field(key).append(float: value) }
    func encode(_ value: Int, forKey key: Key) throws { try encoder.field(key).append(Int64(value)) }
    func encode(_ value: Int8, forKey key: Key) throws { try encoder.field(key).append(integer: value) }
    func encode(_ value: Int16, forKey key: Key) throws { try encoder.field(key).append(integer: value) }
    func encode(_ value: Int32, forKey key: Key) throws { try encoder.field(key).append(integer: value) }
    func encode(_ value: Int64, forKey key: Key) throws { try encoder.field(key).append(value) }
    func encode(_ value: UInt, forKey key: Key) throws { try encoder.field(key).append(integer: value) }
    func encode(_ value: UInt8, forKey key: Key) throws { try encoder.field(key).append(integer: value) }
    func encode(_ value: UInt16, forKey key: Key) throws { try encoder.field(key).append(integer: value) }
    func encode(_ value: UInt32, forKey key: Key) throws { try encoder.field(key).append(integer: value) }
    func encode(_ value: UInt64, forKey key: Key) throws { try encoder.field(key).append(integer: value) }
    func encode<T: Encodable>(_ value: T, forKey key: Key) throws { try encoder.field(key, value) }

    func nestedContainer<NestedKey: CodingKey>(
        keyedBy type: NestedKey.Type, forKey key: Key
    ) -> KeyedEncodingContainer<NestedKey> {
        encoder.pendingField(key).container(keyedBy: type)
    }

    func nestedUnkeyedContainer(forKey key: Key) -> UnkeyedEncodingContainer {
        encoder.pendingField(key).unkeyedContainer()
    }

    func superEncoder() -> Encoder { encoder.pendingField(AnyKey("super")) }
    func superEncoder(forKey key: Key) -> Encoder { encoder.pendingField(key) }
}

private struct ItemsContainer: UnkeyedEncodingContainer {
    let encoder: ValueEncoder

    var codingPath: [CodingKey] { encoder.codingPath }
    var count: Int { encoder.itemCount }

    func encodeNil() throws { try encoder.item().appendNull() }
    func encode(_ value: Bool) throws { try encoder.item().append(value) }
    func encode(_ value: String) throws { try encoder.item().append(value) }
    func encode(_ value: Double) throws { try encoder.item().append(value) }
    func encode(_ value: Float) throws { try encoder.item().append(float: value) }
    func encode(_ value: Int) throws { try encoder.item().append(Int64(value)) }
    func encode(_ value: Int8) throws { try encoder.item().append(integer: value) }
    func encode(_ value: Int16) throws { try encoder.item().append(integer: value) }
    func encode(_ value: Int32) throws { try encoder.item().append(integer: value) }
    func encode(_ value: Int64) throws { try encoder.item().append(value) }
    func encode(_ value: UInt) throws { try encoder.item().append(integer: value) }
    func encode(_ value: UInt8) throws { try encoder.item().append(integer: value) }
    func encode(_ value: UInt16) throws { try encoder.item().append(integer: value) }
    func encode(_ value: UInt32) throws { try encoder.item().append(integer: value) }
    func encode(_ value: UInt64) throws { try encoder.item().append(integer: value) }
    func encode<T: Encodable>(_ value: T) throws { try encoder.item(value) }

    func nestedContainer<NestedKey: CodingKey>(
        keyedBy type: NestedKey.Type
    ) -> KeyedEncodingContainer<NestedKey> {
        encoder.pendingItem().container(keyedBy: type)
    }

    func nestedUnkeyedContainer() -> UnkeyedEncodingContainer {
        encoder.pendingItem().unkeyedContainer()
    }

    func superEncoder() -> Encoder { encoder.pendingItem() }
}

private struct ValueContainer: SingleValueEncodingContainer {
    let encoder: ValueEncoder

    var codingPath: [CodingKey] { encoder.codingPath }

    func encodeNil() throws { try encoder.single { $0.appendNull() } }
    func encode(_ value: Bool) throws { try encoder.single { $0.append(value) } }
    func encode(_ value: String) throws { try encoder.single { $0.append(value) } }
    func encode(_ value: Double) throws { try encoder.single { $0.append(value) } }
    func encode(_ value: Float) throws { try encoder.single { $0.append(float: value) } }
    func encode(_ value: Int) throws { try encoder.single { $0.append(Int64(value)) } }
    func encode(_ value: Int8) throws { try encoder.single { try $0.append(integer: value) } }
    func encode(_ value: Int16) throws { try encoder.single { try $0.append(integer: value) } }
    func encode(_ value: Int32) throws { try encoder.single { try $0.append(integer: value) } }
    func encode(_ value: Int64) throws { try encoder.single { $0.append(value) } }
    func encode(_ value: UInt) throws { try encoder.single { try $0.append(integer: value) } }
    func encode(_ value: UInt8) throws { try encoder.single { try $0.append(integer: value) } }
    func encode(_ value: UInt16) throws { try encoder.single { try $0.append(integer: value) } }
    func encode(_ value: UInt32) throws { try encoder.single { try $0.append(integer: value) } }
    func encode(_ value: UInt64) throws { try encoder.single { try $0.append(integer: value) } }
    func encode<T: Encodable>(_ value: T) throws { try encoder.single(value) }
}
