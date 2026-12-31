struct Output {
    struct Block {
        var start: Int
        var body: Int
        var end: Int
        let isLeaf: Bool
        let isRecord: Bool
    }

    private(set) var bytes: [UInt8] = []
    private(set) var blocks: [Block] = []

    var count: Int { bytes.count }

    static func varintSize(_ value: UInt64) -> Int {
        (70 - (value | 1).leadingZeroBitCount) / 7
    }

    static func zigzag(_ value: Int64) -> UInt64 {
        UInt64(bitPattern: value << 1 ^ value >> 63)
    }

    mutating func byte(_ value: UInt8) {
        bytes.append(value)
    }

    mutating func append<Bytes: Collection>(_ content: Bytes) where Bytes.Element == UInt8 {
        bytes.append(contentsOf: content)
    }

    mutating func append(_ other: Output) {
        let shift = bytes.count
        bytes.append(contentsOf: other.bytes)
        for block in other.blocks {
            blocks.append(Block(
                start: block.start + shift,
                body: block.body + shift,
                end: block.end + shift,
                isLeaf: block.isLeaf,
                isRecord: block.isRecord
            ))
        }
    }

    mutating func appendSized(_ content: Output, minBlock: Int, isRecord: Bool) {
        let start = count
        varint(UInt64(content.count))
        let body = count
        append(content)
        if !content.blocks.isEmpty || content.count >= minBlock {
            blocks.append(Block(
                start: start, body: body, end: count, isLeaf: content.blocks.isEmpty, isRecord: isRecord
            ))
        }
    }

    mutating func varint(_ value: UInt64) {
        var rest = value
        while rest > 127 {
            bytes.append(UInt8(truncatingIfNeeded: rest) | 128)
            rest >>= 7
        }
        bytes.append(UInt8(truncatingIfNeeded: rest))
    }

    mutating func zigzag(_ value: Int64) {
        varint(Self.zigzag(value))
    }

    mutating func popByte() -> UInt8 {
        bytes.popLast() ?? 0
    }

    mutating func planes(_ values: [UInt64], byteWidth: Int) {
        let count = values.count
        let packed = [UInt8](unsafeUninitializedCapacity: count * byteWidth) { target, written in
            values.withUnsafeBufferPointer { source in
                for plane in 0..<byteWidth {
                    let shift = UInt64(plane * 8)
                    let start = plane * count
                    for i in 0..<count {
                        target[start + i] = UInt8(truncatingIfNeeded: source[i] >> shift)
                    }
                }
            }
            written = count * byteWidth
        }
        bytes.append(contentsOf: packed)
    }

    mutating func bitmap(_ count: Int, _ isSet: (Int) -> Bool) {
        var current: UInt8 = 0
        for i in 0..<count {
            if isSet(i) { current |= 1 << UInt8(i & 7) }
            if i & 7 == 7 {
                bytes.append(current)
                current = 0
            }
        }
        if count & 7 != 0 { bytes.append(current) }
    }

    static func bitWidth(for maximum: UInt64) -> Int {
        let bits = 64 - maximum.leadingZeroBitCount
        return bits <= 2 ? bits : 1 << (Int.bitWidth - (bits - 1).leadingZeroBitCount)
    }

    static func unsignedSize(count: Int, maximum: UInt64) -> Int {
        switch count {
        case 0: return 0
        case 1: return varintSize(maximum)
        default: return 1 + (count * bitWidth(for: maximum) + 7) / 8
        }
    }

    mutating func unsigned(_ values: [UInt64]) {
        guard values.count > 1 else {
            if let value = values.first { varint(value) }
            return
        }
        var all: UInt64 = 0
        for value in values {
            all |= value
        }
        let width = Self.bitWidth(for: all)
        bytes.append(UInt8(truncatingIfNeeded: width))
        guard width > 0 else { return }
        if width >= 8 { return planes(values, byteWidth: width / 8) }
        let perByte = 8 / width
        var current: UInt8 = 0
        var slot = 0
        for value in values {
            current |= UInt8(truncatingIfNeeded: value) << UInt8(slot * width)
            slot += 1
            if slot == perByte {
                bytes.append(current)
                current = 0
                slot = 0
            }
        }
        if slot > 0 { bytes.append(current) }
    }

    mutating func lengths(_ values: [Int]) {
        unsigned(values.map { UInt64($0) })
    }

    mutating func signed(_ values: [Int64]) {
        guard values.count > 1 else {
            if let value = values.first { zigzag(value) }
            return
        }
        let first = values[0]
        var low = first
        var high = first
        var lowStep = Int64.max
        var highStep = Int64.min
        var hasOverflow = false
        var previous = first
        for value in values.dropFirst() {
            low = min(low, value)
            high = max(high, value)
            let (step, overflow) = value.subtractingReportingOverflow(previous)
            hasOverflow = hasOverflow || overflow
            lowStep = min(lowStep, step)
            highStep = max(highStep, step)
            previous = value
        }
        let count = values.count
        let spread = UInt64(bitPattern: high &- low)
        let direct = Self.varintSize(Self.zigzag(low)) + Self.unsignedSize(count: count, maximum: spread)
        if !hasOverflow {
            let stepSpread = UInt64(bitPattern: highStep &- lowStep)
            let delta = Self.varintSize(Self.zigzag(first)) + Self.varintSize(Self.zigzag(lowStep))
                + Self.unsignedSize(count: count - 1, maximum: stepSpread)
            if delta < direct {
                byte(1)
                zigzag(first)
                zigzag(lowStep)
                unsigned((1..<count).map { UInt64(bitPattern: values[$0] &- values[$0 - 1] &- lowStep) })
                return
            }
        }
        byte(0)
        zigzag(low)
        unsigned(values.map { UInt64(bitPattern: $0 &- low) })
    }
}
