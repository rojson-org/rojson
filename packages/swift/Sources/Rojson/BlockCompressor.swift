struct BlockCompressor {
    static let minBlock = 4096
    private static let minDocument = 65536
    private static let meanBlock = 32768
    private static let minDeflate = 48
    private static let minSampled = 65536
    private static let fastFrom = 1 << 20
    private static let level: Int32 = 6
    private static let fastLevel: Int32 = 3

    private let source: UnsafeBufferPointer<UInt8>
    private let blocks: [Output.Block]
    private let compressed: [[UInt8]?]
    private var nextBlock = 0
    private var nextLeaf = 0

    static func compress(_ document: Output) -> [UInt8] {
        let bodySize = document.count - Format.headerSize
        guard bodySize >= minDeflate else { return document.bytes }
        let level = bodySize > fastFrom ? fastLevel : level
        return document.bytes.withUnsafeBufferPointer { source in
            inBlocks(source, document.blocks, level) ?? whole(source, level) ?? document.bytes
        }
    }

    private static func whole(_ source: UnsafeBufferPointer<UInt8>, _ level: Int32) -> [UInt8]? {
        let body = UnsafeBufferPointer(rebasing: source[Format.headerSize...])
        guard let deflated = deflate(body, level) else { return nil }
        var output = Output()
        output.append(Format.magic)
        output.byte(Format.version | Flag.deflated)
        output.varint(UInt64(body.count))
        output.append(deflated)
        return output.count < source.count ? output.bytes : nil
    }

    private static func inBlocks(
        _ source: UnsafeBufferPointer<UInt8>, _ blocks: [Output.Block], _ level: Int32
    ) -> [UInt8]? {
        let bodySize = source.count - Format.headerSize
        let leaves = blocks.filter(\.isLeaf).sorted { $0.start < $1.start }
        let total = leaves.reduce(0) { $0 + $1.end - $1.body }
        guard bodySize >= minDocument, leaves.count > 1, total >= bodySize / 8 * 7, total >= leaves.count * meanBlock
        else { return nil }
        let compressed = leaves.map { deflate(UnsafeBufferPointer(rebasing: source[$0.body..<$0.end]), level) }
        var compressor = BlockCompressor(
            source: source, blocks: blocks.sorted { $0.start < $1.start }, compressed: compressed
        )
        return compressor.rebuild(0..<source.count).bytes
    }

    private init(source: UnsafeBufferPointer<UInt8>, blocks: [Output.Block], compressed: [[UInt8]?]) {
        self.source = source
        self.blocks = blocks
        self.compressed = compressed
    }

    private mutating func rebuild(_ range: Range<Int>) -> Output {
        var output = Output()
        var position = range.lowerBound
        while nextBlock < blocks.count, blocks[nextBlock].start < range.upperBound {
            let block = blocks[nextBlock]
            nextBlock += 1
            output.append(source[position..<block.start])
            position = block.end
            guard block.isLeaf else {
                let inner = rebuild(block.body..<block.end)
                output.varint(UInt64(inner.count))
                output.append(inner.bytes)
                continue
            }
            let deflated = compressed[nextLeaf]
            nextLeaf += 1
            let size = UInt64(block.end - block.body)
            guard let deflated, Output.varintSize(size) + deflated.count < block.end - block.body else {
                output.append(source[block.start..<block.end])
                continue
            }
            let kind = output.popByte()
            if block.isRecord {
                output.byte(RecordMark.deflated)
                output.byte(kind & ~RecordMark.hasSize)
            } else {
                output.byte(kind | Flag.deflated)
            }
            output.varint(UInt64(Output.varintSize(size) + deflated.count))
            output.varint(size)
            output.append(deflated)
        }
        output.append(source[position..<range.upperBound])
        return output
    }

    private static func deflate(_ bytes: UnsafeBufferPointer<UInt8>, _ level: Int32) -> [UInt8]? {
        isIncompressible(bytes) ? nil : Deflate.compress(bytes, level: level)
    }

    private static func isIncompressible(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        guard bytes.count >= minSampled else { return false }
        let short = 8192
        let long = 32768
        let samples = (0..<5).map { ((bytes.count - short) / 4 * $0, short) } + [((bytes.count - long) / 2, long)]
        return samples.allSatisfy { start, size in
            let sample = UnsafeBufferPointer(rebasing: bytes[start..<start + size])
            guard let deflated = Deflate.compress(sample, level: level) else { return true }
            return deflated.count >= size / 100 * 99
        }
    }
}
