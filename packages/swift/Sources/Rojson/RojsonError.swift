import Foundation

/// An error found while writing or reading ROJSON bytes.
///
/// A valid document that does not match the requested Swift type throws `DecodingError`, as `JSONDecoder` does.
public enum RojsonError: Error, Equatable, Sendable {
    /// The bytes are truncated, corrupted or do not follow the format.
    case invalidDocument(String)

    /// The document needs more values or bytes than the decoder allows.
    case limitExceeded(String)

    /// The value has no representation in the format, such as more than 128 levels of nesting.
    case unsupportedValue(String)
}

extension RojsonError {
    static let tooDeep = RojsonError.unsupportedValue("more than \(Format.maxDepth) levels of nesting")
    static let truncated = RojsonError.invalidDocument("truncated content")
    static let invalidText = RojsonError.invalidDocument("invalid UTF-8")
    static let integerOutOfRange = RojsonError.invalidDocument("integer out of range")
    static let indexOutOfRange = RojsonError.invalidDocument("index out of range")
    static let tooManyValues = RojsonError.limitExceeded("too many values")
}

extension RojsonError: LocalizedError, CustomStringConvertible {
    public var description: String {
        switch self {
        case .invalidDocument(let reason): return "Invalid ROJSON document: \(reason)"
        case .limitExceeded(let reason): return "ROJSON limit exceeded: \(reason)"
        case .unsupportedValue(let reason): return "Value not supported by ROJSON: \(reason)"
        }
    }

    public var errorDescription: String? { description }
}
