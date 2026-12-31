import Foundation

/// Writes values as ROJSON bytes, in the way that `JSONEncoder` writes them as JSON.
///
/// `Data` is written as bytes, `Date` as text in ISO 8601 with up to microseconds, `UUID` and `URL` as text.
///
/// ```swift
/// let data = try RojsonEncoder().encode(orders)
/// ```
public struct RojsonEncoder: Sendable {
    /// Whether to compress the document when that makes it smaller.
    public var compresses: Bool

    /// Information made available to the `Encodable` types.
    public var userInfo: [CodingUserInfoKey: any Sendable] = [:]

    /// Creates an encoder.
    public init(compresses: Bool = true) {
        self.compresses = compresses
    }

    /// Writes a value as ROJSON bytes. Use `RojsonValue` for data without a type of its own.
    ///
    /// - Throws: `RojsonError` if the value has no representation in the format, or an error thrown by the value.
    public func encode<T: Encodable>(_ value: T) throws -> Data {
        let builder = ColumnBuilder()
        try ValueEncoder.encode(value, into: builder, path: nil, depth: 0, userInfo: userInfo)
        return try DocumentWriter.write(builder, compresses: compresses)
    }
}
