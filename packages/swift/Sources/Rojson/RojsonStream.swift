import Foundation

/// Writes records little by little, in blocks, to a file or a connection.
///
/// ```swift
/// let writer = try RojsonStreamWriter(file: handle)
/// for order in orders { try writer.write(order) }
/// try writer.flush()
/// ```
public final class RojsonStreamWriter {
    private let encoder: RojsonEncoder
    private let recordsPerBlock: Int
    private let output: (Data) throws -> Void
    private var records = ColumnBuilder()
    private var list: ListBuilder

    /// Creates a writer that hands over the bytes as they become ready.
    ///
    /// - Parameters:
    ///   - appending: Pass `true` to continue a stream that already exists.
    ///   - recordsPerBlock: How many records stay in memory before they are written.
    ///   - output: Receives the bytes to store or send.
    public init(
        appending: Bool = false,
        recordsPerBlock: Int = 1000,
        encoder: RojsonEncoder = RojsonEncoder(),
        output: @escaping (Data) throws -> Void
    ) throws {
        self.encoder = encoder
        self.recordsPerBlock = max(recordsPerBlock, 1)
        self.output = output
        list = records.beginList()
        if !appending { try output(Data(Format.streamMagic)) }
    }

    /// Creates a writer over an open file. The file is not closed by the writer.
    public convenience init(
        file: FileHandle,
        appending: Bool = false,
        recordsPerBlock: Int = 1000,
        encoder: RojsonEncoder = RojsonEncoder()
    ) throws {
        if appending { try file.seekToEnd() }
        try self.init(appending: appending, recordsPerBlock: recordsPerBlock, encoder: encoder) {
            try file.write(contentsOf: $0)
        }
    }

    /// Adds a record.
    public func write<T: Encodable>(_ record: T) throws {
        let position = CodingPath(nil, AnyKey(index: list.lengths.last ?? 0))
        try ValueEncoder.encode(record, into: list.items, path: position, depth: 1, userInfo: encoder.userInfo)
        list.lengths[0] += 1
        if list.lengths[0] >= recordsPerBlock { try flush() }
    }

    /// Writes the records that are still in memory. Call it after the last record.
    public func flush() throws {
        guard list.lengths[0] > 0 else { return }
        let document = try DocumentWriter.write(records, compresses: encoder.compresses)
        var block = Output()
        block.varint(UInt64(document.count))
        block.append(document)
        records = ColumnBuilder()
        list = records.beginList()
        try output(Data(block.bytes))
    }
}

/// Reads, one at a time, the records written by `RojsonStreamWriter`. Only one block stays in memory.
///
/// ```swift
/// let reader = RojsonStreamReader(Order.self, file: handle)
/// while let order = try reader.next() { print(order) }
/// ```
public final class RojsonStreamReader<Record: Decodable> {
    private static var chunkSize: Int { 65536 }

    private let decoder: RojsonDecoder
    private let input: (Int) throws -> Data?
    private var assembler: BlockAssembler
    private var records: ArraySlice<Record> = []
    private var chunk = Data()
    private var isAtEnd = false

    /// Creates a reader over a source of bytes.
    ///
    /// - Parameter input: Receives how many bytes are wanted and returns up to that many, or `nil` at the end.
    public init(
        _ type: Record.Type = Record.self,
        decoder: RojsonDecoder = RojsonDecoder(),
        input: @escaping (Int) throws -> Data?
    ) {
        self.decoder = decoder
        self.input = input
        assembler = BlockAssembler(maxBytes: decoder.maxBytes)
    }

    /// Creates a reader over an open file. The file is not closed by the reader.
    public convenience init(
        _ type: Record.Type = Record.self,
        file: FileHandle,
        decoder: RojsonDecoder = RojsonDecoder()
    ) {
        self.init(type, decoder: decoder) { try file.read(upToCount: $0) }
    }

    /// The next record, or `nil` at the end of the stream.
    public func next() throws -> Record? {
        while records.isEmpty {
            if let block = try assembler.next(from: &chunk) {
                records = try decoder.decodeList(Record.self, from: block)[...]
            } else if isAtEnd {
                try assembler.finish()
                return nil
            } else {
                chunk = try input(Self.chunkSize) ?? Data()
                isAtEnd = chunk.isEmpty
            }
        }
        return records.popFirst()
    }
}

/// The records of a stream that arrives as asynchronous bytes, such as `URLSession.AsyncBytes`.
///
/// ```swift
/// let (bytes, _) = try await URLSession.shared.bytes(from: url)
/// for try await order in RojsonAsyncRecords(Order.self, from: bytes) { print(order) }
/// ```
public struct RojsonAsyncRecords<Bytes: AsyncSequence, Record: Decodable>: AsyncSequence
where Bytes.Element == UInt8 {
    public typealias Element = Record

    private let bytes: Bytes
    private let decoder: RojsonDecoder

    /// Creates the sequence of records contained in the bytes.
    public init(_ type: Record.Type = Record.self, from bytes: Bytes, decoder: RojsonDecoder = RojsonDecoder()) {
        self.bytes = bytes
        self.decoder = decoder
    }

    public func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(bytes: bytes.makeAsyncIterator(), decoder: decoder)
    }

    public struct AsyncIterator: AsyncIteratorProtocol {
        private var bytes: Bytes.AsyncIterator
        private let decoder: RojsonDecoder
        private var assembler: BlockAssembler
        private var records: ArraySlice<Record> = []

        init(bytes: Bytes.AsyncIterator, decoder: RojsonDecoder) {
            self.bytes = bytes
            self.decoder = decoder
            assembler = BlockAssembler(maxBytes: decoder.maxBytes)
        }

        public mutating func next() async throws -> Record? {
            while records.isEmpty {
                guard let byte = try await bytes.next() else {
                    try assembler.finish()
                    return nil
                }
                if let block = try assembler.push(byte) {
                    records = try decoder.decodeList(Record.self, from: block)[...]
                }
            }
            return records.popFirst()
        }
    }
}

struct BlockAssembler {
    private enum State {
        case signature
        case size(UInt64, shift: UInt64)
        case content(Int)
    }

    private static let maxShift: UInt64 = 49

    private let maxBytes: Int
    private var state = State.signature
    private var content = Data()

    init(maxBytes: Int?) {
        self.maxBytes = min(max(maxBytes ?? Limits.maxBytes, 0), Format.maxSize)
    }

    mutating func next(from chunk: inout Data) throws -> Data? {
        while let first = chunk.first {
            if case .content(let size) = state {
                let part = chunk.prefix(size - content.count)
                content.append(part)
                chunk = chunk.dropFirst(part.count)
                if let block = takeBlock(size) { return block }
            } else {
                chunk = chunk.dropFirst()
                if let block = try push(first) { return block }
            }
        }
        return nil
    }

    mutating func push(_ byte: UInt8) throws -> Data? {
        switch state {
        case .signature:
            guard byte == Format.streamMagic[content.count] else {
                throw RojsonError.invalidDocument("the content is not a ROJSON stream")
            }
            content.append(byte)
            if content.count == Format.streamMagic.count { restart() }
            return nil
        case .size(let value, let shift):
            guard shift <= Self.maxShift else { throw RojsonError.invalidDocument("invalid block size") }
            let total = value | UInt64(byte & 127) << shift
            guard byte < 128 else {
                state = .size(total, shift: shift + 7)
                return nil
            }
            guard total <= UInt64(maxBytes) else {
                throw RojsonError.limitExceeded("block larger than the limit of bytes")
            }
            state = .content(Int(total))
            return takeBlock(Int(total))
        case .content(let size):
            content.append(byte)
            return takeBlock(size)
        }
    }

    func finish() throws {
        guard case .size(_, shift: 0) = state else { throw RojsonError.truncated }
    }

    private mutating func takeBlock(_ size: Int) -> Data? {
        guard content.count == size else { return nil }
        defer { restart() }
        return content
    }

    private mutating func restart() {
        content = Data()
        state = .size(0, shift: 0)
    }
}
