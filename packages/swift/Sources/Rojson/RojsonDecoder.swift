import Foundation

/// Reads values from ROJSON bytes, in the way that `JSONDecoder` reads them from JSON.
///
/// ```swift
/// let orders = try RojsonDecoder().decode([Order].self, from: data)
/// ```
public struct RojsonDecoder: Sendable {
    /// Names of the fields to read from the outermost object, or list of objects. `nil` reads all of them.
    ///
    /// Fields left out are skipped, so the type to decode must declare them as optional or not at all.
    public var fields: [String]?

    /// How many values a document may hold.
    ///
    /// `nil` allows 262,144 plus 8 for each byte received, up to 50 million. In a stream, it applies to each block.
    public var maxValues: Int?

    /// How many bytes decompression may produce.
    ///
    /// `nil` allows 16 MiB plus 64 for each byte received, up to 1 GiB. In a stream, it applies to each block, whose
    /// own size may not exceed it either.
    public var maxBytes: Int?

    /// Information made available to the `Decodable` types.
    public var userInfo: [CodingUserInfoKey: any Sendable] = [:]

    /// Creates a decoder. Limits that are not given follow the size of the input.
    public init(fields: [String]? = nil, maxValues: Int? = nil, maxBytes: Int? = nil) {
        self.fields = fields
        self.maxValues = maxValues
        self.maxBytes = maxBytes
    }

    /// Reads a value from ROJSON bytes. Use `RojsonValue.self` for data without a type of its own.
    ///
    /// - Throws: `RojsonError` if the bytes are invalid or exceed the limits, `DecodingError` if the data does not
    ///   match the type.
    public func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let column = try DocumentReader.read(data, fields: fields, maxValues: maxValues, maxBytes: maxBytes)
        return try CellDecoder(cell: column.resolve(0), path: nil, session: DecodingSession(userInfo: userInfo)).unbox(type)
    }

    func decodeList<T: Decodable>(_ type: T.Type, from data: Data) throws -> [T] {
        let column = try DocumentReader.read(data, fields: fields, maxValues: maxValues, maxBytes: maxBytes)
        guard let (items, range) = column.resolve(0).column.items(at: 0) else {
            throw RojsonError.invalidDocument("the block is not a list")
        }
        let session = DecodingSession(userInfo: userInfo)
        return try range.map { row in
            try CellDecoder(
                cell: items.resolve(row), path: CodingPath(nil, AnyKey(index: row)), session: session
            ).unbox(type)
        }
    }
}
