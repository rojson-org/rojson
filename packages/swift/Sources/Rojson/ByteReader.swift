struct ByteReader {
    let bytes: [UInt8]
    private(set) var position: Int
    let end: Int

    var remaining: Int { end - position }

    init(_ bytes: [UInt8], _ range: Range<Int>) {
        self.bytes = bytes
        position = range.lowerBound
        end = range.upperBound
    }

    mutating func take(_ count: Int) throws -> Range<Int> {
        guard count >= 0, count <= end - position else { throw RojsonError.truncated }
        let start = position
        position += count
        return start..<position
    }

    mutating func byte() throws -> UInt8 {
        guard position < end else { throw RojsonError.truncated }
        position += 1
        return bytes[position - 1]
    }

    func peek() -> UInt8? {
        position < end ? bytes[position] : nil
    }

    mutating func varint() throws -> UInt64 {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        while shift < 70 {
            let next = try byte()
            if shift == 63, next > 1 { break }
            value |= UInt64(next & 127) << shift
            if next < 128 { return value }
            shift += 7
        }
        throw RojsonError.invalidDocument("number larger than 64 bits")
    }

    mutating func length() throws -> Int {
        guard let length = Int(exactly: try varint()) else { throw RojsonError.truncated }
        return length
    }

    mutating func zigzag() throws -> Int64 {
        let value = try varint()
        return Int64(bitPattern: value >> 1 ^ (0 &- (value & 1)))
    }

    mutating func sized() throws -> Range<Int> {
        try take(try length())
    }

    mutating func throughZero() throws -> Range<Int> {
        guard let zero = bytes[position..<end].firstIndex(of: 0) else { throw RojsonError.truncated }
        let start = position
        position = zero + 1
        return start..<zero
    }

    mutating func recordName() throws -> Range<Int> {
        guard let control = bytes[position..<end].firstIndex(where: { $0 < 0x20 }) else {
            throw RojsonError.truncated
        }
        let start = position
        position = control
        return start..<control
    }

    func string(_ range: Range<Int>) throws -> String {
        try bytes.withUnsafeBufferPointer { buffer in
            let text = UnsafeBufferPointer(rebasing: buffer[range])
            guard UTF8Check.scan(text) != .invalid else { throw RojsonError.invalidText }
            return String(decoding: text, as: UTF8.self)
        }
    }

    mutating func bitmap(_ count: Int) throws -> Bitmap {
        Bitmap(bytes[try take(count / 8 + (count & 7 == 0 ? 0 : 1))], count: count)
    }

    mutating func unsigned(_ count: Int) throws -> [UInt64]? {
        guard count > 1 else { return count == 0 ? [] : [try varint()] }
        let width = Int(try byte())
        guard width <= 64, width & (width - 1) == 0 || width == 0 else {
            throw RojsonError.invalidDocument("invalid width \(width)")
        }
        guard width > 0 else { return nil }
        let (bits, overflow) = count.multipliedReportingOverflow(by: width)
        guard !overflow else { throw RojsonError.truncated }
        let range = try take(bits / 8 + (bits & 7 == 0 ? 0 : 1))
        return bytes.withUnsafeBufferPointer { buffer in
            let source = UnsafeBufferPointer(rebasing: buffer[range])
            return [UInt64](unsafeUninitializedCapacity: count) { target, written in
                if width < 8 {
                    let perByteShift = (8 / width).trailingZeroBitCount
                    let slotMask = 8 / width - 1
                    let valueMask = UInt8(1 << width) - 1
                    for i in 0..<count {
                        let slot = UInt8(truncatingIfNeeded: (i & slotMask) * width)
                        target[i] = UInt64(source[i >> perByteShift] >> slot & valueMask)
                    }
                } else {
                    for i in 0..<count {
                        target[i] = UInt64(source[i])
                    }
                    for plane in 1..<max(width / 8, 1) {
                        let start = plane * count
                        let shift = UInt64(plane * 8)
                        for i in 0..<count {
                            target[i] |= UInt64(source[start + i]) << shift
                        }
                    }
                }
                written = count
            }
        }
    }

    mutating func signed(_ count: Int) throws -> Integers {
        guard count > 1 else {
            return count == 0 ? Integers(first: 0, step: 0) : Integers(first: try zigzag(), step: 0)
        }
        let mode = try byte()
        switch mode {
        case 0:
            let low = try zigzag()
            guard let offsets = try unsigned(count) else { return Integers(first: low, step: 0) }
            var hasOverflow = false
            let values = offsets.map { offset -> Int64 in
                let value = low &+ Int64(bitPattern: offset)
                hasOverflow = hasOverflow || value < low
                return value
            }
            guard !hasOverflow else { throw RojsonError.integerOutOfRange }
            return Integers(values)
        case 1:
            let first = try zigzag()
            let low = try zigzag()
            guard let offsets = try unsigned(count - 1) else {
                return try Integers(first: first, step: low, checking: count)
            }
            var values: [Int64] = []
            values.reserveCapacity(count)
            values.append(first)
            var previous = first
            for offset in offsets {
                let (base, baseOverflow) = previous.addingReportingOverflow(low)
                let value = base &+ Int64(bitPattern: offset)
                let wraps = (baseOverflow ? (low < 0 ? -1 : 1) : 0) + (value < base ? 1 : 0)
                guard wraps == 0 else { throw RojsonError.integerOutOfRange }
                values.append(value)
                previous = value
            }
            return Integers(values)
        default:
            throw RojsonError.invalidDocument("invalid integer mode \(mode)")
        }
    }

    mutating func positions(_ count: Int, below limit: Int) throws -> [Int32] {
        guard let values = try unsigned(count) else {
            guard limit > 0 || count == 0 else { throw RojsonError.indexOutOfRange }
            return [Int32](repeating: 0, count: count)
        }
        return try values.map {
            guard $0 < UInt64(limit) else { throw RojsonError.indexOutOfRange }
            return Int32(truncatingIfNeeded: $0)
        }
    }

    mutating func spans(_ count: Int, limit: Int, orThrow error: RojsonError) throws -> Spans {
        guard let lengths = try unsigned(count) else { return Spans(empty: count) }
        var total: UInt64 = 0
        var ends: [Int32] = []
        ends.reserveCapacity(count + 1)
        ends.append(0)
        for length in lengths {
            guard length <= UInt64(limit), total + length <= UInt64(limit) else { throw error }
            total += length
            ends.append(Int32(truncatingIfNeeded: total))
        }
        return Spans(ends: ends)
    }

    mutating func texts(_ count: Int) throws -> TextSpans {
        let spans: Spans
        let range: Range<Int>
        let terminator: Int
        if count > 1, peek() == Format.zeroTerminated {
            position += 1
            let start = position
            var ends: [Int32] = [0]
            for _ in 0..<count {
                _ = try throughZero()
                ends.append(Int32(truncatingIfNeeded: position - start))
            }
            spans = Spans(ends: ends)
            range = start..<position
            terminator = 1
        } else {
            let lengthLimit = remaining
            spans = try self.spans(count, limit: lengthLimit, orThrow: .truncated)
            range = try take(spans.total)
            terminator = 0
        }
        let texts = TextSpans(bytes: bytes, start: range.lowerBound, spans: spans, terminator: terminator)
        guard texts.isValid(range) else { throw RojsonError.invalidText }
        return texts
    }
}

struct Integers {
    private let values: [Int64]
    private let first: Int64
    private let step: Int64

    init(_ values: [Int64]) {
        self.values = values
        first = 0
        step = 0
    }

    init(first: Int64, step: Int64) {
        values = []
        self.first = first
        self.step = step
    }

    init(first: Int64, step: Int64, checking count: Int) throws {
        let (high, low) = step.multipliedFullWidth(by: Int64(count - 1))
        let (sum, carry) = low.addingReportingOverflow(UInt64(bitPattern: first))
        let top = high &+ (first >> 63) &+ (carry ? 1 : 0)
        guard top == Int64(bitPattern: sum) >> 63 else { throw RojsonError.integerOutOfRange }
        self.init(first: first, step: step)
    }

    @inline(__always)
    subscript(row: Int) -> Int64 {
        values.isEmpty ? first &+ step &* Int64(row) : values[row]
    }

    func areAll(in range: ClosedRange<Int64>, count: Int) -> Bool {
        guard count > 0 else { return true }
        if values.isEmpty { return range.contains(first) && range.contains(self[count - 1]) }
        return values.allSatisfy { $0 >= range.lowerBound && $0 <= range.upperBound }
    }
}

struct Spans {
    let count: Int
    private let ends: [Int32]

    init(empty count: Int) {
        self.count = count
        ends = []
    }

    init(ends: [Int32]) {
        count = ends.count - 1
        self.ends = ends
    }

    var total: Int { Int(ends.last ?? 0) }

    @inline(__always)
    subscript(row: Int) -> Range<Int> {
        ends.isEmpty ? 0..<0 : Int(ends[row])..<Int(ends[row + 1])
    }
}

struct TextSpans {
    let bytes: [UInt8]
    let start: Int
    let spans: Spans
    let terminator: Int

    @inline(__always)
    subscript(row: Int) -> Range<Int> {
        let span = spans[row]
        return start + span.lowerBound..<start + span.upperBound - (span.isEmpty ? 0 : terminator)
    }

    func string(_ row: Int) -> String {
        bytes.withUnsafeBufferPointer {
            String(decoding: UnsafeBufferPointer(rebasing: $0[self[row]]), as: UTF8.self)
        }
    }

    func isValid(_ range: Range<Int>) -> Bool {
        bytes.withUnsafeBufferPointer { buffer in
            switch UTF8Check.scan(UnsafeBufferPointer(rebasing: buffer[range])) {
            case .ascii: return true
            case .invalid: return false
            case .unicode:
                return (0..<spans.count).allSatisfy { row in
                    let text = self[row]
                    return text.isEmpty || buffer[text.lowerBound] & 0xc0 != 0x80
                }
            }
        }
    }
}

struct Bitmap {
    let count: Int
    private let words: [UInt64]
    private let ranks: [Int32]
    let setCount: Int

    init(_ bytes: ArraySlice<UInt8>, count: Int) {
        self.count = count
        var words: [UInt64] = []
        var ranks: [Int32] = []
        words.reserveCapacity(bytes.count / 8 + 1)
        ranks.reserveCapacity(bytes.count / 8 + 1)
        var total = 0
        var word: UInt64 = 0
        var filled = 0
        for (position, byte) in bytes.enumerated() {
            word |= UInt64(byte) << UInt64(filled * 8)
            filled += 1
            if filled == 8 || position == bytes.count - 1 {
                let used = count - words.count * 64
                if used < 64 { word &= (1 << UInt64(used)) - 1 }
                ranks.append(Int32(truncatingIfNeeded: total))
                words.append(word)
                total += word.nonzeroBitCount
                word = 0
                filled = 0
            }
        }
        self.words = words
        self.ranks = ranks
        setCount = total
    }

    @inline(__always)
    subscript(row: Int) -> Bool {
        words[row >> 6] >> UInt64(row & 63) & 1 != 0
    }

    @inline(__always)
    func clearBefore(_ row: Int) -> Int {
        let word = words[row >> 6] & ((1 << UInt64(row & 63)) - 1)
        return row - Int(ranks[row >> 6]) - word.nonzeroBitCount
    }
}
