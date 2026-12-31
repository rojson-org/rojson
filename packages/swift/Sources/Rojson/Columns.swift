import Foundation

struct Cell {
    let column: Column
    let row: Int

    var value: RojsonValue { column.value(at: row) }
}

class Column {
    func resolve(_ row: Int) -> Cell { Cell(column: self, row: row) }
    func value(at row: Int) -> RojsonValue { .null }
    func isNull(at row: Int) -> Bool { false }
    func bool(at row: Int) -> Bool? { nil }
    func integer(at row: Int) -> Int64? { nil }
    func bigInteger(at row: Int) -> RojsonBigInt? { nil }
    func double(at row: Int) -> Double? { nil }
    func string(at row: Int) -> String? { nil }
    func data(at row: Int) -> Data? { nil }
    func date(at row: Int) -> Date? { nil }
    func url(at row: Int) -> URL? { string(at: row).flatMap { URL(string: $0) } }
    func items(at row: Int) -> (column: Column, range: Range<Int>)? { nil }
    func record(at row: Int) -> Record? { nil }
}

protocol Record {
    var names: [String] { get }
    var hasSharedKeys: Bool { get nonmutating set }
    func field(_ name: String) -> Cell?
}

final class NullColumn: Column {
    override func isNull(at row: Int) -> Bool { true }
}

final class NullableColumn: Column {
    private let nulls: Bitmap
    private let values: Column
    private let null = NullColumn()

    init(nulls: Bitmap, values: Column) {
        self.nulls = nulls
        self.values = values
    }

    override func resolve(_ row: Int) -> Cell {
        nulls[row] ? Cell(column: null, row: 0) : values.resolve(nulls.clearBefore(row))
    }

    override func value(at row: Int) -> RojsonValue {
        nulls[row] ? .null : values.value(at: nulls.clearBefore(row))
    }
}

final class IntegerColumn: Column {
    private let values: Integers

    init(_ values: Integers) {
        self.values = values
    }

    override func value(at row: Int) -> RojsonValue { .integer(values[row]) }
    override func integer(at row: Int) -> Int64? { values[row] }
}

final class DecimalColumn: Column {
    private let values: Integers
    private let power: Double

    init(_ values: Integers, power: Double) {
        self.values = values
        self.power = power
    }

    override func value(at row: Int) -> RojsonValue { .double(Double(values[row]) / power) }
    override func double(at row: Int) -> Double? { Double(values[row]) / power }
}

final class DoubleColumn: Column {
    private let bytes: [UInt8]
    private let start: Int
    private let count: Int

    init(bytes: [UInt8], start: Int, count: Int) {
        self.bytes = bytes
        self.start = start
        self.count = count
    }

    private func number(_ row: Int) -> Double {
        var bits: UInt64 = 0
        for plane in 0..<8 {
            bits |= UInt64(bytes[start + plane * count + row]) << UInt64(plane * 8)
        }
        return Double(bitPattern: bits)
    }

    override func value(at row: Int) -> RojsonValue { .double(number(row)) }
    override func double(at row: Int) -> Double? { number(row) }
}

final class BoolColumn: Column {
    private let values: Bitmap

    init(_ values: Bitmap) {
        self.values = values
    }

    override func value(at row: Int) -> RojsonValue { .bool(values[row]) }
    override func bool(at row: Int) -> Bool? { values[row] }
}

final class TextColumn: Column {
    private let texts: TextSpans

    init(_ texts: TextSpans) {
        self.texts = texts
    }

    override func value(at row: Int) -> RojsonValue { .string(texts.string(row)) }
    override func string(at row: Int) -> String? { texts.string(row) }
}

final class BigIntegerColumn: Column {
    private let digits: TextSpans

    init(_ digits: TextSpans) {
        self.digits = digits
    }

    override func value(at row: Int) -> RojsonValue {
        let text = digits.string(row)
        return Int64(text).map { .integer($0) } ?? .bigInteger(RojsonBigInt(canonical: text))
    }

    override func integer(at row: Int) -> Int64? {
        digits[row].count > 20 ? nil : Int64(digits.string(row))
    }

    override func bigInteger(at row: Int) -> RojsonBigInt? {
        RojsonBigInt(canonical: digits.string(row))
    }
}

final class DateColumn: Column {
    private let layout: DateLayout
    private let values: Integers

    init(_ layout: DateLayout, _ values: Integers) {
        self.layout = layout
        self.values = values
    }

    override func value(at row: Int) -> RojsonValue { .string(layout.text(for: values[row])) }
    override func string(at row: Int) -> String? { layout.text(for: values[row]) }
    override func date(at row: Int) -> Date? { layout.date(for: values[row]) }
}

final class UUIDColumn: Column {
    private static let digits = Array("0123456789abcdef".utf8)
    private let bytes: [UInt8]
    private let start: Int

    init(bytes: [UInt8], start: Int) {
        self.bytes = bytes
        self.start = start
    }

    private func text(_ row: Int) -> String {
        String(unsafeUninitializedCapacity: 36) { buffer in
            var writer = DigitWriter(buffer: buffer)
            for i in 0..<16 {
                if i == 4 || i == 6 || i == 8 || i == 10 { writer.byte(0x2d) }
                let byte = bytes[start + row * 16 + i]
                writer.byte(Self.digits[Int(byte >> 4)])
                writer.byte(Self.digits[Int(byte & 15)])
            }
            return writer.count
        }
    }

    override func value(at row: Int) -> RojsonValue { .string(text(row)) }
    override func string(at row: Int) -> String? { text(row) }
}

final class BlobColumn: Column {
    private let bytes: [UInt8]
    private let start: Int
    private let spans: Spans

    init(bytes: [UInt8], start: Int, spans: Spans) {
        self.bytes = bytes
        self.start = start
        self.spans = spans
    }

    private func blob(_ row: Int) -> Data {
        let span = spans[row]
        return Data(bytes[start + span.lowerBound..<start + span.upperBound])
    }

    override func value(at row: Int) -> RojsonValue { .bytes(blob(row)) }
    override func data(at row: Int) -> Data? { blob(row) }
}

final class DictionaryColumn: Column {
    private let unique: Column
    private let uniqueCount: Int
    private let indices: [Int32]
    private var values: [RojsonValue?] = []
    private var urls: [Int: URL?] = [:]

    init(unique: Column, uniqueCount: Int, indices: [Int32]) {
        self.unique = unique
        self.uniqueCount = uniqueCount
        self.indices = indices
    }

    override func value(at row: Int) -> RojsonValue {
        let index = Int(indices[row])
        if values.isEmpty { values = [RojsonValue?](repeating: nil, count: uniqueCount) }
        if let value = values[index] { return value }
        let value = unique.value(at: index)
        values[index] = value
        return value
    }

    override func integer(at row: Int) -> Int64? { unique.integer(at: Int(indices[row])) }
    override func double(at row: Int) -> Double? { unique.double(at: Int(indices[row])) }
    override func date(at row: Int) -> Date? { unique.date(at: Int(indices[row])) }
    override func string(at row: Int) -> String? { value(at: row).stringValue }
    override func data(at row: Int) -> Data? { value(at: row).dataValue }

    override func bigInteger(at row: Int) -> RojsonBigInt? {
        if case .bigInteger(let value) = value(at: row) { return value }
        return nil
    }

    override func url(at row: Int) -> URL? {
        let index = Int(indices[row])
        if let known = urls[index] { return known }
        let url = unique.url(at: index)
        urls[index] = .some(url)
        return url
    }
}

final class ListColumn: Column {
    private let spans: Spans
    private let values: Column

    init(spans: Spans, values: Column) {
        self.spans = spans
        self.values = values
    }

    override func value(at row: Int) -> RojsonValue { .array(spans[row].map { values.value(at: $0) }) }
    override func items(at row: Int) -> (column: Column, range: Range<Int>)? { (values, spans[row]) }
}

final class MixedColumn: Column {
    private let parts: [Column]
    private let tags: [Int32]
    private let rows: [Int32]

    init(parts: [Column], tags: [Int32], rows: [Int32]) {
        self.parts = parts
        self.tags = tags
        self.rows = rows
    }

    override func resolve(_ row: Int) -> Cell { parts[Int(tags[row])].resolve(Int(rows[row])) }
    override func value(at row: Int) -> RojsonValue { parts[Int(tags[row])].value(at: Int(rows[row])) }
}

final class RecordsColumn: Column {
    private let records: [ObjectColumn]

    init(_ records: [ObjectColumn]) {
        self.records = records
    }

    override func resolve(_ row: Int) -> Cell { Cell(column: records[row], row: 0) }
    override func value(at row: Int) -> RojsonValue { records[row].value(at: 0) }
}

final class ObjectColumn: Column {
    struct Field {
        let name: String
        let absent: Bitmap?
        let values: Column

        @inline(__always)
        func row(_ row: Int) -> Int? {
            guard let absent else { return row }
            return absent[row] ? nil : absent.clearBefore(row)
        }
    }

    fileprivate let fields: [Field]
    fileprivate var expected = 0
    fileprivate var hasSharedKeys = false
    private let hasAbsent: Bool
    private lazy var table = NameTable(fields.map(\.name))
    private var lastPresent: [Int] = []
    private var lastTable: NameTable?

    init(_ fields: [Field]) {
        self.fields = fields
        hasAbsent = fields.contains { $0.absent != nil }
    }

    fileprivate func position(of name: String) -> Int? {
        if expected < fields.count, fields[expected].name.isIdentical(to: name) {
            expected += 1
            return expected - 1
        }
        guard let position = table.position(of: name) else { return nil }
        expected = position + 1
        return position
    }

    override func value(at row: Int) -> RojsonValue {
        guard hasAbsent else {
            return .object(RojsonObject(table: table, values: fields.map { $0.values.value(at: row) }))
        }
        var present: [Int] = []
        var values: [RojsonValue] = []
        for (position, field) in fields.enumerated() {
            guard let valueRow = field.row(row) else { continue }
            present.append(position)
            values.append(field.values.value(at: valueRow))
        }
        if let lastTable, lastPresent == present {
            return .object(RojsonObject(table: lastTable, values: values))
        }
        let names = NameTable(present.map { fields[$0].name })
        lastPresent = present
        lastTable = names
        return .object(RojsonObject(table: names, values: values))
    }

    override func record(at row: Int) -> Record? { ObjectRow(column: self, row: row) }
}

struct ObjectRow: Record {
    let column: ObjectColumn
    let row: Int

    var hasSharedKeys: Bool {
        get { column.hasSharedKeys }
        nonmutating set { column.hasSharedKeys = newValue }
    }

    var names: [String] {
        column.fields.compactMap { $0.row(row) == nil ? nil : $0.name }
    }

    func field(_ name: String) -> Cell? {
        guard let position = column.position(of: name) else { return nil }
        let field = column.fields[position]
        return field.row(row).map { field.values.resolve($0) }
    }
}

final class MapColumn: Column {
    private let spans: Spans
    private let entryNames: [String]
    private let entryRows: [Int32]?
    private let values: Column

    init(spans: Spans, names: [String], rows: [Int32]?, values: Column) {
        self.spans = spans
        entryNames = names
        entryRows = rows
        self.values = values
    }

    fileprivate func cell(_ entry: Int) -> Cell {
        values.resolve(valueRow(entry))
    }

    private func valueRow(_ entry: Int) -> Int {
        guard let entryRows else { return entry }
        return Int(entryRows[entry])
    }

    override func value(at row: Int) -> RojsonValue {
        let range = spans[row]
        let items = range.map { values.value(at: valueRow($0)) }
        return .object(RojsonObject(table: NameTable(Array(entryNames[range])), values: items))
    }

    override func record(at row: Int) -> Record? {
        let range = spans[row]
        return MapRow(column: self, start: range.lowerBound, table: NameTable(Array(entryNames[range])))
    }
}

final class MapRow: Record {
    private let column: MapColumn
    private let start: Int
    private let table: NameTable
    private var expected = 0
    var hasSharedKeys = false

    init(column: MapColumn, start: Int, table: NameTable) {
        self.column = column
        self.start = start
        self.table = table
    }

    var names: [String] { table.names }

    func field(_ name: String) -> Cell? {
        if expected < table.names.count, table.names[expected].isIdentical(to: name) {
            expected += 1
            return column.cell(start + expected - 1)
        }
        guard let position = table.position(of: name) else { return nil }
        expected = position + 1
        return column.cell(start + position)
    }
}
