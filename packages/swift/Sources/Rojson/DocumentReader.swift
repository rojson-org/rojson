import Foundation

struct DocumentReader {
    private final class Quota {
        private var values: Int
        private var bytes: Int

        init(values: Int?, bytes: Int?, documentSize size: Int) {
            self.values = min(max(values ?? Limits.values(documentSize: size), 0), Format.maxSize)
            self.bytes = min(max(bytes ?? Limits.bytes(documentSize: size), 0), Format.maxSize)
        }

        var remainingValues: Int { values }

        func spend(values count: Int) throws {
            guard count <= values else { throw RojsonError.tooManyValues }
            values -= count
        }

        func spend(bytes count: Int) throws {
            guard count <= bytes else { throw RojsonError.limitExceeded("too many decompressed bytes") }
            bytes -= count
        }

        func spend(name: String, uses: Int) throws {
            let size = name.utf8.count
            guard size > Limits.freeNameSize else { return }
            let (total, overflow) = size.multipliedReportingOverflow(by: uses)
            guard !overflow, total <= bytes else { throw RojsonError.limitExceeded("field names too long") }
            bytes -= total
        }
    }

    private var input: ByteReader
    private let quota: Quota
    private var isInflated: Bool

    private init(input: ByteReader, quota: Quota, isInflated: Bool) {
        self.input = input
        self.quota = quota
        self.isInflated = isInflated
    }

    static func read(_ data: Data, fields: [String]?, maxValues: Int?, maxBytes: Int?) throws -> Column {
        guard data.starts(with: Format.magic) else { throw RojsonError.invalidDocument("missing signature") }
        guard !data.starts(with: Format.streamMagic) else {
            throw RojsonError.invalidDocument("the content is a stream, use RojsonStreamReader")
        }
        guard data.count <= Format.maxSize else { throw RojsonError.limitExceeded("document larger than 2 GB") }
        let bytes = [UInt8](data)
        guard bytes.count >= Format.headerSize, bytes[3] & ~Flag.deflated == Format.version else {
            throw RojsonError.invalidDocument("unsupported version")
        }
        let end = bytes.count - Format.checksumSize
        guard end > Format.headerSize else { throw RojsonError.truncated }
        let expected = bytes[end...].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        let checksum = bytes.withUnsafeBufferPointer { Deflate.checksum(UnsafeBufferPointer(rebasing: $0[..<end])) }
        guard checksum == expected else { throw RojsonError.invalidDocument("CRC mismatch") }
        var reader = DocumentReader(
            input: ByteReader(bytes, Format.headerSize..<end),
            quota: Quota(values: maxValues, bytes: maxBytes, documentSize: bytes.count),
            isInflated: false
        )
        if bytes[3] & Flag.deflated != 0 { try reader.inflate() }
        let column = try reader.column(1, depth: 0, fields: fields.map { Set($0.map(ExactKey.init)) })
        try reader.finish()
        return column
    }

    private mutating func inflate() throws {
        let size = try input.length()
        try quota.spend(bytes: size)
        let range = input.position..<input.end
        let inflated = try input.bytes.withUnsafeBufferPointer {
            try Deflate.inflate(UnsafeBufferPointer(rebasing: $0[range]), size: size)
        }
        input = ByteReader(inflated, 0..<inflated.count)
        isInflated = true
    }

    private func finish() throws {
        guard input.remaining == 0 else { throw RojsonError.invalidDocument("unexpected bytes at the end") }
    }

    private mutating func column(_ count: Int, depth: Int, fields: Set<ExactKey>? = nil) throws -> Column {
        guard depth <= Format.maxDepth else {
            throw RojsonError.invalidDocument("more than \(Format.maxDepth) levels of nesting")
        }
        try quota.spend(values: count)
        return try column(try input.byte(), count, depth, fields)
    }

    private mutating func column(
        _ kind: UInt8, _ count: Int, _ depth: Int, _ fields: Set<ExactKey>?
    ) throws -> Column {
        guard kind & Flag.hasNulls != 0 else { return try payload(kind, count, depth, fields) }
        let nulls = try input.bitmap(count)
        let values = try payload(kind & ~Flag.hasNulls, count - nulls.setCount, depth, fields)
        return NullableColumn(nulls: nulls, values: values)
    }

    private mutating func payload(
        _ kind: UInt8, _ count: Int, _ depth: Int, _ fields: Set<ExactKey>?
    ) throws -> Column {
        switch kind {
        case Kind.null: return NullColumn()
        case Kind.bool: return BoolColumn(try input.bitmap(count))
        case Kind.list: return try list(count, depth, fields)
        case Kind.object: return try object(count, depth, fields)
        case Kind.mixed: return try mixed(count, depth, fields)
        case Kind.map: return try map(count, depth, fields)
        case Kind.records where count > 1: return try records(count, depth, fields)
        case Kind.dictionary: return try dictionary(count)
        default: return try scalar(kind, count)
        }
    }

    private mutating func scalar(_ kind: UInt8, _ count: Int) throws -> Column {
        switch kind {
        case Kind.integer: return IntegerColumn(try input.signed(count))
        case Kind.double:
            guard count <= input.remaining / 8 else { throw RojsonError.truncated }
            return DoubleColumn(bytes: input.bytes, start: try input.take(count * 8).lowerBound, count: count)
        case Kind.decimal:
            let scale = Int(try input.byte())
            guard scale <= Format.maxScale else { throw RojsonError.invalidDocument("invalid scale \(scale)") }
            let values = try input.signed(count)
            guard values.areAll(in: -Format.safeInteger...Format.safeInteger, count: count) else {
                throw RojsonError.integerOutOfRange
            }
            return DecimalColumn(values, power: Format.powersOfTen[scale])
        case Kind.text: return TextColumn(try input.texts(count))
        case Kind.bigInteger:
            let digits = try input.texts(count)
            for row in 0..<count where !RojsonBigInt.isCanonical(digits.bytes[digits[row]]) {
                throw RojsonError.invalidDocument("invalid big integer")
            }
            return BigIntegerColumn(digits)
        case Kind.date: return try dates(count)
        case Kind.uuid:
            guard count <= input.remaining / 16 else { throw RojsonError.truncated }
            return UUIDColumn(bytes: input.bytes, start: try input.take(count * 16).lowerBound)
        case Kind.bytes:
            let spans = try input.spans(count, limit: input.remaining, orThrow: .truncated)
            return BlobColumn(bytes: input.bytes, start: try input.take(spans.total).lowerBound, spans: spans)
        default: throw RojsonError.invalidDocument("unknown type \(kind)")
        }
    }

    private mutating func dates(_ count: Int) throws -> Column {
        let code = try input.byte()
        let zone = Array(input.bytes[try input.sized()])
        guard let layout = DateLayout(validating: code, zone: zone) else {
            throw RojsonError.invalidDocument("invalid date layout")
        }
        let values = try input.signed(count)
        guard values.areAll(in: layout.validRange, count: count) else {
            throw RojsonError.invalidDocument("date out of range")
        }
        return DateColumn(layout, values)
    }

    private mutating func dictionary(_ count: Int) throws -> Column {
        let uniqueCount = try input.length()
        guard uniqueCount <= count else {
            throw RojsonError.invalidDocument("dictionary larger than its column")
        }
        try quota.spend(values: uniqueCount)
        let kind = try input.byte()
        guard Kind.isScalar(kind) else { throw RojsonError.invalidDocument("invalid dictionary type") }
        let unique = try scalar(kind, uniqueCount)
        let indices = try input.positions(count, below: uniqueCount)
        return DictionaryColumn(unique: unique, uniqueCount: uniqueCount, indices: indices)
    }

    private mutating func list(_ count: Int, _ depth: Int, _ fields: Set<ExactKey>?) throws -> Column {
        let spans = try input.spans(count, limit: quota.remainingValues, orThrow: .tooManyValues)
        return ListColumn(spans: spans, values: try column(spans.total, depth: depth + 1, fields: fields))
    }

    private mutating func mixed(_ count: Int, _ depth: Int, _ fields: Set<ExactKey>?) throws -> Column {
        let partCount = try input.length()
        guard partCount <= count else { throw RojsonError.invalidDocument("too many types in a mixed column") }
        let tags = try input.positions(count, below: partCount)
        var counts = [Int32](repeating: 0, count: partCount)
        let rows = tags.map { tag -> Int32 in
            counts[Int(tag)] += 1
            return counts[Int(tag)] - 1
        }
        let parts = try counts.map { try column(Int($0), depth: depth + 1, fields: fields) }
        return MixedColumn(parts: parts, tags: tags, rows: rows)
    }

    private mutating func records(_ count: Int, _ depth: Int, _ fields: Set<ExactKey>?) throws -> Column {
        guard count <= input.remaining else { throw RojsonError.truncated }
        var records: [ObjectColumn] = []
        for _ in 0..<count {
            records.append(try object(1, depth, fields))
        }
        return RecordsColumn(records)
    }

    private mutating func map(_ count: Int, _ depth: Int, _ fields: Set<ExactKey>?) throws -> Column {
        let spans = try input.spans(count, limit: quota.remainingValues, orThrow: .tooManyValues)
        let total = spans.total
        try quota.spend(values: total)
        let kind = try input.byte()
        guard Kind.isTextual(kind) else { throw RojsonError.invalidDocument("field name is not text") }
        let keys = kind == Kind.dictionary ? try dictionary(total) : try scalar(kind, total)
        let names = try (0..<total).map { row -> String in
            guard let name = keys.string(at: row) else {
                throw RojsonError.invalidDocument("field name is not text")
            }
            try quota.spend(name: name, uses: 1)
            return name
        }
        for row in 0..<count where spans[row].count > 1 {
            guard Set(names[spans[row]].lazy.map(ExactKey.init)).count == spans[row].count else {
                throw RojsonError.invalidDocument("repeated field")
            }
        }
        let values = try column(total, depth: depth + 1)
        guard let fields else { return MapColumn(spans: spans, names: names, rows: nil, values: values) }
        var keptNames: [String] = []
        var keptRows: [Int32] = []
        var ends: [Int32] = [0]
        for row in 0..<count {
            for entry in spans[row] where fields.contains(ExactKey(names[entry])) {
                keptNames.append(names[entry])
                keptRows.append(Int32(truncatingIfNeeded: entry))
            }
            ends.append(Int32(truncatingIfNeeded: keptRows.count))
        }
        return MapColumn(spans: Spans(ends: ends), names: keptNames, rows: keptRows, values: values)
    }
}

extension DocumentReader {
    private mutating func object(_ count: Int, _ depth: Int, _ requested: Set<ExactKey>?) throws -> ObjectColumn {
        var fields: [ObjectColumn.Field] = []
        var seen = Set<ExactKey>()
        var remaining = Int.max
        if count != 1 {
            remaining = try input.length()
            try quota.spend(values: remaining)
        }
        while remaining > 0 {
            guard let (name, kind) = count == 1 ? try recordHeader() : try fieldHeader() else { break }
            remaining -= 1
            guard seen.insert(ExactKey(name)).inserted else {
                throw RojsonError.invalidDocument("repeated field")
            }
            if count > 1 { try quota.spend(name: name, uses: count) }
            let isRequested = requested?.contains(ExactKey(name)) ?? true
            let field: ObjectColumn.Field
            if kind & Flag.hasSize != 0 {
                let range = try input.sized()
                guard isRequested else { continue }
                field = try sizedField(name, kind, range, count, depth)
            } else if kind & Flag.deflated != 0 {
                throw RojsonError.invalidDocument("compressed block without its size")
            } else if count == 1, kind == Kind.text {
                field = try zeroTerminatedField(name)
            } else {
                field = try self.field(name, kind, count, depth)
            }
            if isRequested { fields.append(field) }
        }
        return ObjectColumn(fields)
    }

    private mutating func fieldHeader() throws -> (String, UInt8)? {
        (try input.string(try input.sized()), try input.byte())
    }

    private mutating func recordHeader() throws -> (String, UInt8)? {
        let name = try input.string(try input.recordName())
        let mark = try input.byte()
        switch mark {
        case RecordMark.end:
            guard name.isEmpty else { throw RojsonError.invalidDocument("field name without a value") }
            return nil
        case RecordMark.deflated:
            let kind = try input.byte()
            guard kind < RecordMark.deflated else { throw RojsonError.invalidDocument("unknown type \(kind)") }
            return (name, kind | Flag.hasSize | Flag.deflated)
        default:
            let isSized = mark & RecordMark.hasSize != 0
            return (name, isSized ? mark & ~RecordMark.hasSize | Flag.hasSize : mark)
        }
    }

    private mutating func zeroTerminatedField(_ name: String) throws -> ObjectColumn.Field {
        try quota.spend(values: 1)
        let text = try input.throughZero()
        let spans = Spans(ends: [0, Int32(truncatingIfNeeded: text.count)])
        let values = TextSpans(bytes: input.bytes, start: text.lowerBound, spans: spans, terminator: 0)
        guard values.isValid(text) else { throw RojsonError.invalidText }
        return ObjectColumn.Field(name: name, absent: nil, values: TextColumn(values))
    }

    private func sizedField(
        _ name: String, _ kind: UInt8, _ range: Range<Int>, _ count: Int, _ depth: Int
    ) throws -> ObjectColumn.Field {
        var reader = DocumentReader(input: ByteReader(input.bytes, range), quota: quota, isInflated: isInflated)
        if kind & Flag.deflated != 0 {
            guard !isInflated else {
                throw RojsonError.invalidDocument("compressed block inside another")
            }
            try reader.inflate()
        }
        let field = try reader.field(name, kind, count, depth)
        try reader.finish()
        return field
    }

    private mutating func field(
        _ name: String, _ kind: UInt8, _ count: Int, _ depth: Int
    ) throws -> ObjectColumn.Field {
        var absent: Bitmap?
        var present = count
        if kind & Flag.hasAbsent != 0 {
            try quota.spend(values: count / 8 + (count & 7 == 0 ? 0 : 1))
            let bitmap = try input.bitmap(count)
            absent = bitmap
            present -= bitmap.setCount
        }
        let pure = kind & ~(Flag.hasAbsent | Flag.hasSize | Flag.deflated)
        let values = try column(of: pure, present, depth: depth + 1)
        return ObjectColumn.Field(name: name, absent: absent, values: values)
    }

    private mutating func column(of kind: UInt8, _ count: Int, depth: Int) throws -> Column {
        guard depth <= Format.maxDepth else {
            throw RojsonError.invalidDocument("more than \(Format.maxDepth) levels of nesting")
        }
        try quota.spend(values: count)
        return try column(kind, count, depth, nil)
    }
}
