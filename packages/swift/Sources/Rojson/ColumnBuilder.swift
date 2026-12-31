import Foundation

final class ColumnBuilder {
    @exclusivity(unchecked) private(set) var count = 0
    @exclusivity(unchecked) private(set) var tags: [UInt8] = []
    @exclusivity(unchecked) private(set) var uniform = Kind.null
    @exclusivity(unchecked) private(set) var integers: [Int64] = []
    @exclusivity(unchecked) private(set) var bigIntegers: [Int: String] = [:]
    @exclusivity(unchecked) private(set) var doubles: [Double] = []
    @exclusivity(unchecked) private(set) var bools: [Bool] = []
    @exclusivity(unchecked) private(set) var texts = ByteList()
    @exclusivity(unchecked) private(set) var blobs = ByteList()
    @exclusivity(unchecked) private(set) var list: ListBuilder?
    @exclusivity(unchecked) private(set) var object: ObjectBuilder?

    var kinds: [UInt8] {
        if tags.isEmpty { return count == 0 || uniform == Kind.null ? [] : [uniform] }
        var seen: UInt16 = 0
        var order: [UInt8] = []
        for tag in tags where tag != Kind.null && seen & (1 << UInt16(tag)) == 0 {
            seen |= 1 << UInt16(tag)
            order.append(tag)
        }
        return order
    }

    func kind(at row: Int) -> UInt8 {
        tags.isEmpty ? uniform : tags[row]
    }

    func weight(limit: Int) -> Int {
        var total = count + texts.bytes.count + blobs.bytes.count
        if let list, total <= limit { total += list.items.weight(limit: limit) }
        for field in object?.fields ?? [] {
            if total > limit { break }
            total += field.values.weight(limit: limit)
        }
        return total
    }

    @inline(__always)
    private func push(_ tag: UInt8) {
        if count == 0 {
            uniform = tag
        } else if !tags.isEmpty {
            tags.append(tag)
        } else if tag != uniform {
            tags = [UInt8](repeating: uniform, count: count)
            tags.append(tag)
        }
        count += 1
    }

    func appendNull() {
        push(Kind.null)
    }

    func append(_ value: Bool) {
        push(Kind.bool)
        bools.append(value)
    }

    func append(_ value: Int64) {
        push(Kind.integer)
        integers.append(value)
    }

    func append(_ value: Double) {
        push(Kind.double)
        doubles.append(value)
    }

    func append(_ value: String) {
        push(Kind.text)
        texts.append(value)
    }

    func append(_ value: Data) {
        push(Kind.bytes)
        blobs.append(value)
    }

    func append(_ value: RojsonBigInt) throws {
        if let small = Int64(value.description) { return append(small) }
        guard value.description.utf8.count <= Format.maxDigits else {
            throw RojsonError.unsupportedValue("integer with more than \(Format.maxDigits) characters")
        }
        push(Kind.integer)
        bigIntegers[integers.count] = value.description
        integers.append(0)
    }

    func beginList() -> ListBuilder {
        push(Kind.list)
        let part = list ?? ListBuilder()
        list = part
        part.lengths.append(0)
        return part
    }

    func beginObject() -> ObjectBuilder {
        push(Kind.object)
        let part = object ?? ObjectBuilder()
        object = part
        part.beginRow()
        return part
    }

    func restoring(_ write: () throws -> Void) throws {
        let previous = count
        do {
            try write()
        } catch {
            while count > previous { removeLast() }
            throw error
        }
    }

    func append(_ value: RojsonValue, depth: Int) throws {
        guard depth <= Format.maxDepth else { throw RojsonError.tooDeep }
        try restoring { try appendParts(of: value, depth: depth) }
    }

    private func appendParts(of value: RojsonValue, depth: Int) throws {
        switch value {
        case .null: appendNull()
        case .bool(let value): append(value)
        case .integer(let value): append(value)
        case .bigInteger(let value): try append(value)
        case .double(let value): append(value)
        case .string(let value): append(value)
        case .bytes(let value): append(value)
        case .array(let items):
            let part = beginList()
            for item in items {
                try part.items.append(item, depth: depth + 1)
                part.lengths[part.lengths.count - 1] += 1
            }
        case .object(let object):
            let part = beginObject()
            for (name, value) in object {
                let field = part.position(of: name)
                try part.fields[field].values.append(value, depth: depth + 1)
                part.register(field)
            }
        }
    }

    func removeLast() {
        guard count > 0 else { return }
        let tag = tags.popLast() ?? uniform
        count -= 1
        switch tag {
        case Kind.bool: _ = bools.popLast()
        case Kind.integer:
            _ = integers.popLast()
            if !bigIntegers.isEmpty { bigIntegers[integers.count] = nil }
        case Kind.double: _ = doubles.popLast()
        case Kind.text: texts.removeLast()
        case Kind.bytes: blobs.removeLast()
        case Kind.list: list?.removeLast()
        case Kind.object: object?.removeLast()
        default: break
        }
    }
}

final class ListBuilder {
    @exclusivity(unchecked) var lengths: [Int] = []
    let items = ColumnBuilder()

    func removeLast() {
        for _ in 0..<(lengths.popLast() ?? 0) {
            items.removeLast()
        }
    }
}

final class ObjectBuilder {
    final class Field {
        let name: String
        let values = ColumnBuilder()
        @exclusivity(unchecked) fileprivate var lastRow = -1

        init(name: String) {
            self.name = name
        }
    }

    @exclusivity(unchecked) private(set) var fields: [Field] = []
    @exclusivity(unchecked) private(set) var rowCounts: [Int] = []
    @exclusivity(unchecked) private(set) var rowFields: [Int32] = []
    @exclusivity(unchecked) private var positions: [ExactKey: Int] = [:]
    @exclusivity(unchecked) private var expected = 0

    var total: Int { rowFields.count }

    func beginRow() {
        rowCounts.append(0)
        expected = 0
    }

    func position(of name: String) -> Int {
        if expected < fields.count, fields[expected].name.isIdentical(to: name) {
            expected += 1
            return expected - 1
        }
        let position: Int
        if let known = positions[ExactKey(name)] {
            position = known
        } else {
            position = fields.count
            positions[ExactKey(name)] = position
            fields.append(Field(name: name))
        }
        expected = position + 1
        return position
    }

    func hasField(_ field: Int) -> Bool {
        fields[field].lastRow == rowCounts.count - 1
    }

    func register(_ field: Int) {
        fields[field].lastRow = rowCounts.count - 1
        rowCounts[rowCounts.count - 1] += 1
        rowFields.append(Int32(truncatingIfNeeded: field))
    }

    func remove(_ field: Int) {
        guard let count = rowCounts.last,
              let position = rowFields.suffix(count).lastIndex(of: Int32(truncatingIfNeeded: field))
        else { return }
        rowFields.remove(at: position)
        rowCounts[rowCounts.count - 1] -= 1
        fields[field].lastRow = -1
        fields[field].values.removeLast()
    }

    func removeLast() {
        for _ in 0..<(rowCounts.popLast() ?? 0) {
            guard let field = rowFields.popLast() else { return }
            fields[Int(field)].values.removeLast()
            fields[Int(field)].lastRow = -1
        }
    }
}

final class ValueCursor {
    private let builder: ColumnBuilder
    private var row = 0
    private var scalar = [Int](repeating: 0, count: 16)
    private var entry = 0
    private var items: ValueCursor?
    private var fields: [ValueCursor] = []

    init(_ builder: ColumnBuilder) {
        self.builder = builder
        items = builder.list.map { ValueCursor($0.items) }
        fields = builder.object?.fields.map { ValueCursor($0.values) } ?? []
    }

    func next() -> RojsonValue {
        guard row < builder.count else { return .null }
        let kind = builder.kind(at: row)
        let position = scalar[Int(kind)]
        row += 1
        scalar[Int(kind)] += 1
        switch kind {
        case Kind.bool: return .bool(builder.bools[position])
        case Kind.integer:
            if !builder.bigIntegers.isEmpty, let digits = builder.bigIntegers[position] {
                return .bigInteger(RojsonBigInt(canonical: digits))
            }
            return .integer(builder.integers[position])
        case Kind.double: return .double(builder.doubles[position])
        case Kind.text: return .string(builder.texts.string(position))
        case Kind.bytes: return .bytes(Data(builder.blobs.bytes[builder.blobs.range(position)]))
        case Kind.list:
            guard let list = builder.list, let items else { return .null }
            return .array((0..<list.lengths[position]).map { _ in items.next() })
        case Kind.object:
            return .object(RojsonObject(nextFields(of: position).map { ($0.name, $0.cursor.next()) }))
        default: return .null
        }
    }

    func nextRow() -> [(name: String, value: RojsonValue)] {
        guard row < builder.count else { return [] }
        let position = row
        row += 1
        return nextFields(of: position).map { ($0.name, $0.cursor.next()) }
    }

    private func nextFields(of position: Int) -> [(name: String, cursor: ValueCursor)] {
        guard let object = builder.object else { return [] }
        let start = entry
        entry += object.rowCounts[position]
        return object.rowFields[start..<entry].map { (object.fields[Int($0)].name, fields[Int($0)]) }
    }
}
