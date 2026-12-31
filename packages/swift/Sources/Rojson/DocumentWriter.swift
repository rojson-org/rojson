import Foundation

struct DocumentWriter {
    private struct Encoded {
        var kind: UInt8
        var content: Output
    }

    private static let minSized = 64
    private static let minSizedInRecord = 1024
    private static let minZeroTerminated = 48
    private static let meanZeroTerminated = 6
    private static let maxJoined = 65536
    private static let maxRecords = 16
    private static let maxPlainFields = 32
    private static let maxUniformCheck = 1024
    private static let dictionarySample = 1024

    private let isJoined: Bool

    static func write(_ root: ColumnBuilder, compresses: Bool) throws -> Data {
        let isJoined = compresses && root.weight(limit: maxJoined) <= maxJoined
        let encoded = try DocumentWriter(isJoined: isJoined).column(root, depth: 0)
        var document = Output()
        document.append(Format.magic)
        document.byte(Format.version)
        document.byte(encoded.kind)
        document.append(encoded.content)
        var bytes = compresses ? BlockCompressor.compress(document) : document.bytes
        guard bytes.count <= Format.maxSize else {
            throw RojsonError.unsupportedValue("document larger than 2 GB")
        }
        let checksum = bytes.withUnsafeBufferPointer { Deflate.checksum($0) }
        for shift in stride(from: UInt32(0), to: 32, by: 8) {
            bytes.append(UInt8(truncatingIfNeeded: checksum >> shift))
        }
        return Data(bytes)
    }

    private func column(_ values: ColumnBuilder, depth: Int) throws -> Encoded {
        guard depth <= Format.maxDepth else { throw RojsonError.tooDeep }
        let kinds = values.kinds
        guard let first = kinds.first else { return Encoded(kind: Kind.null, content: Output()) }
        var encoded: Encoded
        if kinds.count > 1 {
            encoded = try mixed(values, kinds, depth)
        } else {
            encoded = try payload(values, first, depth)
        }
        let tags = values.tags
        guard tags.contains(Kind.null) else { return encoded }
        var content = Output()
        content.bitmap(tags.count) { tags[$0] == Kind.null }
        content.append(encoded.content)
        encoded.kind |= Flag.hasNulls
        encoded.content = content
        return encoded
    }

    private func mixed(_ values: ColumnBuilder, _ kinds: [UInt8], _ depth: Int) throws -> Encoded {
        guard depth < Format.maxDepth else { throw RojsonError.tooDeep }
        var ordinals = [UInt64](repeating: 0, count: 16)
        for (ordinal, kind) in kinds.enumerated() {
            ordinals[Int(kind)] = UInt64(ordinal)
        }
        var content = Output()
        content.varint(UInt64(kinds.count))
        content.unsigned(values.tags.filter { $0 != Kind.null }.map { ordinals[Int($0)] })
        for kind in kinds {
            let part = try payload(values, kind, depth + 1)
            content.byte(part.kind)
            content.append(part.content)
        }
        return Encoded(kind: Kind.mixed, content: content)
    }

    private func payload(_ values: ColumnBuilder, _ kind: UInt8, _ depth: Int) throws -> Encoded {
        switch kind {
        case Kind.integer: return integers(values)
        case Kind.double: return doubles(values.doubles)
        case Kind.text: return texts(values.texts)
        case Kind.bool:
            var content = Output()
            content.bitmap(values.bools.count) { values.bools[$0] }
            return Encoded(kind: Kind.bool, content: content)
        case Kind.bytes:
            return Encoded(kind: Kind.bytes, content: chunks(values.blobs))
        case Kind.list:
            guard let list = values.list else { break }
            let items = try column(list.items, depth: depth + 1)
            var content = Output()
            content.lengths(list.lengths)
            content.byte(items.kind)
            content.append(items.content)
            return Encoded(kind: Kind.list, content: content)
        default:
            guard let object = values.object else { break }
            return try objects(values, object, depth)
        }
        return Encoded(kind: Kind.null, content: Output())
    }
}

extension DocumentWriter {
    private func integers(_ values: ColumnBuilder) -> Encoded {
        guard values.bigIntegers.isEmpty else {
            var digits = ByteList()
            for (position, value) in values.integers.enumerated() {
                digits.append(values.bigIntegers[position] ?? String(value))
            }
            return withDictionary(digits) { Encoded(kind: Kind.bigInteger, content: strings($0)) }
        }
        return withDictionary(values.integers, key: { $0 }) {
            var content = Output()
            content.signed($0)
            return Encoded(kind: Kind.integer, content: content)
        }
    }

    private func doubles(_ values: [Double]) -> Encoded {
        withDictionary(values, key: { $0.bitPattern }) {
            if let content = Self.decimals($0) { return Encoded(kind: Kind.decimal, content: content) }
            var content = Output()
            content.planes($0.map(\.bitPattern), byteWidth: 8)
            return Encoded(kind: Kind.double, content: content)
        }
    }

    private func texts(_ values: ByteList) -> Encoded {
        withDictionary(values) { list in
            if let content = Self.uuids(list) { return Encoded(kind: Kind.uuid, content: content) }
            if let content = Self.dates(list) { return Encoded(kind: Kind.date, content: content) }
            return Encoded(kind: Kind.text, content: strings(list))
        }
    }

    private func withDictionary<Value, Key: Hashable>(
        _ values: [Value], key: (Value) -> Key, encode: ([Value]) -> Encoded
    ) -> Encoded {
        let direct = encode(values)
        let count = values.count
        guard count > 1, direct.content.count > count else { return direct }
        if count > Self.dictionarySample {
            let sample = Set(values[..<Self.dictionarySample].lazy.map(key))
            if sample.count == Self.dictionarySample { return direct }
        }
        var positions: [Key: UInt64] = [:]
        var unique: [Value] = []
        var indices: [UInt64] = []
        indices.reserveCapacity(count)
        for value in values {
            let next = UInt64(unique.count)
            let position = positions[key(value), default: next]
            if position == next {
                guard 2 * (unique.count + 1) <= count else { return direct }
                positions[key(value)] = next
                unique.append(value)
            }
            indices.append(position)
        }
        return smaller(direct, encode(unique), unique.count, indices)
    }

    private func withDictionary(_ values: ByteList, encode: (ByteList) -> Encoded) -> Encoded {
        let direct = encode(values)
        let count = values.count
        guard count > 1, direct.content.count > count else { return direct }
        var finder = TextIndex(maxCount: count / 2)
        var indices: [UInt64] = []
        indices.reserveCapacity(count)
        for i in 0..<count {
            guard let position = finder.insert(values, i) else { return direct }
            indices.append(UInt64(position))
            if i == Self.dictionarySample - 1, count > Self.dictionarySample, finder.firsts.count > i {
                return direct
            }
        }
        var unique = ByteList()
        for first in finder.firsts {
            unique.append(values.bytes[values.range(first)])
        }
        return smaller(direct, encode(unique), unique.count, indices)
    }

    private func smaller(_ direct: Encoded, _ unique: Encoded, _ count: Int, _ indices: [UInt64]) -> Encoded {
        var content = Output()
        content.varint(UInt64(count))
        content.byte(unique.kind)
        content.append(unique.content)
        content.unsigned(indices)
        return content.count < direct.content.count ? Encoded(kind: Kind.dictionary, content: content) : direct
    }

    private func chunks(_ values: ByteList) -> Output {
        var content = Output()
        content.lengths((0..<values.count).map { values.length($0) })
        content.append(values.bytes)
        return content
    }

    private func strings(_ values: ByteList) -> Output {
        let count = values.count
        let size = values.bytes.count
        guard isJoined, count > 1, size + count >= Self.minZeroTerminated,
              size >= Self.meanZeroTerminated * count, !values.bytes.contains(0)
        else { return chunks(values) }
        var content = Output()
        content.byte(Format.zeroTerminated)
        for i in 0..<count {
            content.append(values.bytes[values.range(i)])
            content.byte(0)
        }
        return content
    }

    private static func decimals(_ values: [Double]) -> Output? {
        var scaled = [Int64](repeating: 0, count: values.count)
        let limit = Double(Format.safeInteger)
        for value in values where value == 0 && value.sign == .minus {
            return nil
        }
        search: for scale in 0...Format.maxScale {
            let power = Format.powersOfTen[scale]
            for i in values.indices {
                let rounded = (values[i] * power).rounded(.toNearestOrEven)
                guard rounded.magnitude <= limit else { return nil }
                guard rounded / power == values[i] else { continue search }
                scaled[i] = Int64(rounded)
            }
            var content = Output()
            content.byte(UInt8(truncatingIfNeeded: scale))
            content.signed(scaled)
            return content
        }
        return nil
    }

    private static func uuids(_ values: ByteList) -> Output? {
        guard values.count > 0, values.bytes.count == 36 * values.count else { return nil }
        var content = Output()
        for i in 0..<values.count {
            let range = values.range(i)
            guard range.count == 36 else { return nil }
            var high: UInt8?
            for (position, byte) in values.bytes[range].enumerated() {
                if position == 8 || position == 13 || position == 18 || position == 23 {
                    guard byte == 0x2d else { return nil }
                    continue
                }
                let digit: UInt8
                switch byte {
                case 0x30...0x39: digit = byte - 0x30
                case 0x61...0x66: digit = byte - 0x61 + 10
                default: return nil
                }
                if let first = high {
                    content.byte(first << 4 | digit)
                    high = nil
                } else {
                    high = digit
                }
            }
        }
        return content
    }

    private static func dates(_ values: ByteList) -> Output? {
        guard values.count > 0, values.length(0) >= 10 else { return nil }
        let first = values.bytes[values.range(0)]
        guard first.withUnsafeBufferPointer({ Calendar8601.days($0) }) != nil else { return nil }
        return values.bytes.withUnsafeBufferPointer { bytes in
            first.count == 10 ? daysOnly(values, bytes) : timestamps(values, bytes, Array(first))
        }
    }

    private static func daysOnly(_ values: ByteList, _ bytes: UnsafeBufferPointer<UInt8>) -> Output? {
        var days: [Int64] = []
        days.reserveCapacity(values.count)
        for i in 0..<values.count {
            let text = UnsafeBufferPointer(rebasing: bytes[values.range(i)])
            guard text.count == 10, let day = Calendar8601.days(text) else { return nil }
            days.append(day)
        }
        var content = Output()
        content.byte(0)
        content.varint(0)
        content.signed(days)
        return content
    }

    private static func timestamps(
        _ values: ByteList, _ bytes: UnsafeBufferPointer<UInt8>, _ first: [UInt8]
    ) -> Output? {
        guard first.count >= 19, first[10] == 0x54 || first[10] == 0x20 else { return nil }
        var zoneStart = 19
        if zoneStart < first.count, first[zoneStart] == 0x2e {
            zoneStart += 1
            while zoneStart < first.count, first[zoneStart] >= 0x30, first[zoneStart] <= 0x39 {
                zoneStart += 1
            }
        }
        let zone = first[zoneStart...]
        guard Calendar8601.isZone(zone) else { return nil }
        let wholeLength = 19 + zone.count
        var digits = 0
        var omits = false
        for i in 0..<values.count {
            let extra = values.length(i) - wholeLength - 1
            if extra == -1 {
                omits = true
            } else if extra == 3 || extra == 6, digits == 0 || extra == digits {
                digits = extra
            } else {
                return nil
            }
        }
        omits = omits && digits > 0
        var code = UInt8(1 + digits / 3)
        if first[10] == 0x20 { code |= DateLayout.spaceSeparator }
        if omits { code |= DateLayout.omitsZeroFraction }
        let layout = DateLayout(code: code, zone: Array(zone))
        var instants: [Int64] = []
        instants.reserveCapacity(values.count)
        for i in 0..<values.count {
            let text = UnsafeBufferPointer(rebasing: bytes[values.range(i)])
            guard text[10] == first[10], let day = Calendar8601.days(text), let seconds = Calendar8601.seconds(text),
                  text[(text.count - zone.count)...].elementsEqual(zone)
            else { return nil }
            var fraction: Int64 = 0
            if text.count > wholeLength {
                guard text[19] == 0x2e, let value = Calendar8601.number(text, 20, digits), !omits || value != 0
                else { return nil }
                fraction = value
            }
            instants.append((day * 86400 + seconds) * layout.unitsPerSecond + fraction)
        }
        var content = Output()
        content.byte(code)
        content.varint(UInt64(zone.count))
        content.append(zone)
        content.signed(instants)
        return content
    }
}

extension DocumentWriter {
    private func objects(_ values: ColumnBuilder, _ object: ObjectBuilder, _ depth: Int) throws -> Encoded {
        let fields = object.fields.filter { $0.values.count > 0 }
        let count = object.rowCounts.count
        let hasControl = fields.contains { $0.name.utf8.contains { $0 < 0x20 } }
        if prefersMap(fields, count: count, total: object.total) || (count == 1 && hasControl) {
            return try map(object, fields, depth)
        }
        if count == 1 {
            var content = Output()
            for field in fields {
                try recordField(field.name, field.values, depth, into: &content)
            }
            content.byte(RecordMark.end)
            return Encoded(kind: Kind.object, content: content)
        }
        if count <= Self.maxRecords, object.total > 0, !hasControl,
           Self.cells(fields.count, count) >= 2 * Int64(object.total) {
            return try records(object, depth)
        }
        var content = Output()
        content.varint(UInt64(fields.count))
        let present = presentRows(object)
        for (position, field) in object.fields.enumerated() where field.values.count > 0 {
            let encoded = try column(field.values, depth: depth + 1)
            var kind = encoded.kind
            var body = encoded.content
            if let rows = present[position] {
                var marked = Output()
                var rest = rows[...]
                marked.bitmap(count) { row in
                    guard let next = rest.first, Int(next) == row else { return true }
                    rest.removeFirst()
                    return false
                }
                marked.append(body)
                body = marked
                kind |= Flag.hasAbsent
            }
            content.varint(UInt64(field.name.utf8.count))
            content.append(field.name.utf8)
            if !isJoined, body.count >= Self.minSized {
                content.byte(kind | Flag.hasSize)
                content.appendSized(body, minBlock: BlockCompressor.minBlock, isRecord: false)
            } else {
                content.byte(kind)
                content.append(body)
            }
        }
        return Encoded(kind: Kind.object, content: content)
    }

    private func presentRows(_ object: ObjectBuilder) -> [Int: [Int32]] {
        let count = object.rowCounts.count
        var present: [Int: [Int32]] = [:]
        for (position, field) in object.fields.enumerated() where field.values.count > 0 && field.values.count < count {
            present[position] = []
        }
        guard !present.isEmpty else { return present }
        var entry = 0
        for (row, length) in object.rowCounts.enumerated() {
            for field in object.rowFields[entry..<entry + length] {
                present[Int(field)]?.append(Int32(truncatingIfNeeded: row))
            }
            entry += length
        }
        return present
    }

    private func records(_ object: ObjectBuilder, _ depth: Int) throws -> Encoded {
        let cursors = object.fields.map { ValueCursor($0.values) }
        var content = Output()
        var entry = 0
        for length in object.rowCounts {
            for position in object.rowFields[entry..<entry + length] {
                let value = ColumnBuilder()
                try value.append(cursors[Int(position)].next(), depth: depth + 1)
                try recordField(object.fields[Int(position)].name, value, depth, into: &content)
            }
            entry += length
            content.byte(RecordMark.end)
        }
        return Encoded(kind: Kind.records, content: content)
    }

    private func map(_ object: ObjectBuilder, _ fields: [ObjectBuilder.Field], _ depth: Int) throws -> Encoded {
        var names = ByteList()
        var values = ColumnBuilder()
        if object.rowCounts.count == 1, let only = fields.first, fields.count == 1 {
            names.append(only.name)
            values = only.values
        } else {
            let cursors = object.fields.map { ValueCursor($0.values) }
            for position in object.rowFields {
                names.append(object.fields[Int(position)].name)
                try values.append(cursors[Int(position)].next(), depth: depth + 1)
            }
        }
        let keys = texts(names)
        let encoded = try column(values, depth: depth + 1)
        var content = Output()
        content.lengths(object.rowCounts)
        content.byte(keys.kind)
        content.append(keys.content)
        content.byte(encoded.kind)
        content.append(encoded.content)
        return Encoded(kind: Kind.map, content: content)
    }

    private static func cells(_ fields: Int, _ rows: Int) -> Int64 {
        Int64(fields).multipliedReportingOverflow(by: Int64(rows)).partialValue
    }

    private func prefersMap(_ fields: [ObjectBuilder.Field], count: Int, total: Int) -> Bool {
        guard fields.count > Self.maxPlainFields else { return false }
        if Self.cells(fields.count, count) > 8 * Int64(total) { return true }
        guard total < 4 * fields.count else { return false }
        if fields.count > Self.maxUniformCheck { return true }
        return Set(fields.flatMap { $0.values.kinds }).count <= 1
    }

    private func recordField(
        _ name: String, _ value: ColumnBuilder, _ depth: Int, into content: inout Output
    ) throws {
        content.append(name.utf8)
        let encoded = try column(value, depth: depth + 1)
        if encoded.kind == Kind.text {
            let text = value.texts.bytes
            if isJoined || text.count < Self.minSizedInRecord, !text.contains(0) {
                content.byte(Kind.text)
                content.append(text)
                content.byte(0)
                return
            }
        }
        if encoded.kind == Kind.text || (!isJoined && encoded.content.count >= Self.minSizedInRecord) {
            content.byte(encoded.kind | RecordMark.hasSize)
            content.appendSized(encoded.content, minBlock: BlockCompressor.minBlock, isRecord: true)
        } else {
            content.byte(encoded.kind)
            content.append(encoded.content)
        }
    }
}

struct TextIndex {
    private(set) var firsts: [Int] = []
    private var slots: [Int32]
    private let mask: Int
    private let maxCount: Int

    init(maxCount: Int) {
        var size = 16
        while size < 2 * maxCount {
            size *= 2
        }
        slots = [Int32](repeating: -1, count: size)
        mask = size - 1
        self.maxCount = maxCount
    }

    mutating func insert(_ values: ByteList, _ position: Int) -> Int? {
        let range = values.range(position)
        return values.bytes.withUnsafeBufferPointer { bytes in
            let text = UnsafeBufferPointer(rebasing: bytes[range])
            var hasher = Hasher()
            hasher.combine(bytes: UnsafeRawBufferPointer(text))
            var slot = hasher.finalize() & mask
            while slots[slot] >= 0 {
                let known = Int(slots[slot])
                let other = values.range(firsts[known])
                if other.count == range.count,
                   equalBytes(text.baseAddress, UnsafeBufferPointer(rebasing: bytes[other]).baseAddress, range.count) {
                    return known
                }
                slot = (slot + 1) & mask
            }
            guard firsts.count < maxCount else { return nil }
            slots[slot] = Int32(truncatingIfNeeded: firsts.count)
            firsts.append(position)
            return firsts.count - 1
        }
    }
}
