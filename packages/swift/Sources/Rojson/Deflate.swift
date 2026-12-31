import CZlib

enum Deflate {
    private static let rawWindow: Int32 = -15
    private static let memoryLevel: Int32 = 8
    private static let maxRatio = 1032
    private static let chunkSize = 256 * 1024

    static func checksum(_ bytes: UnsafeBufferPointer<UInt8>) -> UInt32 {
        UInt32(truncatingIfNeeded: crc32(0, bytes.baseAddress, uInt(truncatingIfNeeded: bytes.count)))
    }

    static func compress(_ bytes: UnsafeBufferPointer<UInt8>, level: Int32) -> [UInt8]? {
        guard bytes.count <= Format.maxSize else { return nil }
        var stream = z_stream()
        let streamSize = Int32(MemoryLayout<z_stream>.size)
        guard deflateInit2_(
            &stream, level, Z_DEFLATED, rawWindow, memoryLevel, Z_DEFAULT_STRATEGY, ZLIB_VERSION, streamSize
        ) == Z_OK else { return nil }
        defer { deflateEnd(&stream) }
        let bound = Int(deflateBound(&stream, uLong(bytes.count)))
        var finished = false
        let output = [UInt8](unsafeUninitializedCapacity: bound) { buffer, count in
            stream.next_in = UnsafeMutablePointer(mutating: bytes.baseAddress)
            stream.avail_in = uInt(truncatingIfNeeded: bytes.count)
            stream.next_out = buffer.baseAddress
            stream.avail_out = uInt(truncatingIfNeeded: bound)
            finished = deflate(&stream, Z_FINISH) == Z_STREAM_END
            count = finished ? bound - Int(stream.avail_out) : 0
        }
        return finished ? output : nil
    }

    static func inflate(_ bytes: UnsafeBufferPointer<UInt8>, size: Int) throws -> [UInt8] {
        let invalid = RojsonError.invalidDocument("invalid compressed block")
        guard size / maxRatio <= bytes.count, bytes.count <= Format.maxSize else { throw invalid }
        var stream = z_stream()
        guard inflateInit2_(&stream, rawWindow, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw invalid
        }
        defer { inflateEnd(&stream) }
        let capacity = min(size, chunkSize - 1) + 1
        let chunk = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        defer { chunk.deallocate() }
        stream.next_in = UnsafeMutablePointer(mutating: bytes.baseAddress)
        stream.avail_in = uInt(truncatingIfNeeded: bytes.count)
        var output: [UInt8] = []
        var status = Z_OK
        while status == Z_OK, output.count <= size {
            stream.next_out = chunk
            stream.avail_out = uInt(truncatingIfNeeded: capacity)
            status = CZlib.inflate(&stream, Z_NO_FLUSH)
            let produced = capacity - Int(stream.avail_out)
            if status == Z_OK, produced == 0 { break }
            output.append(contentsOf: UnsafeBufferPointer(start: chunk, count: produced))
        }
        guard status == Z_STREAM_END, stream.avail_in == 0, output.count == size else { throw invalid }
        return output
    }
}
