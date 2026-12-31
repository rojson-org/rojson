import Foundation
import Rojson

public enum MarkedJSON {
    public struct ParseError: Error {
        public init() {}
    }

    public static func parse(_ text: String) throws -> RojsonValue {
        var parser = Parser(bytes: Array(text.utf8))
        return try parser.document()
    }

    public static func write(_ value: RojsonValue) -> String {
        switch value {
        case .null: return "null"
        case .bool(let value): return value ? "true" : "false"
        case .integer(let value): return String(value)
        case .bigInteger(let value): return value.description
        case .double(let value):
            if value.isNaN { return #"{"$float":"NaN"}"# }
            if value.isInfinite { return value < 0 ? #"{"$float":"-inf"}"# : #"{"$float":"inf"}"# }
            return "\(value)"
        case .string(let value): return quote(value)
        case .bytes(let value): return #"{"$bytes":"\#(hex(value))"}"#
        case .array(let items): return "[" + items.map(write).joined(separator: ",") + "]"
        case .object(let object):
            return "{" + object.map { quote($0.name) + ":" + write($0.value) }.joined(separator: ",") + "}"
        }
    }

    public static func hex(_ data: Data) -> String {
        let digits = Array("0123456789abcdef".utf8)
        return String(decoding: data.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 15)]] }, as: UTF8.self)
    }

    public static func bytes(hex text: String) -> Data? {
        let digits = text.utf8.compactMap { Character(UnicodeScalar($0)).hexDigitValue }
        guard digits.count == text.utf8.count, digits.count % 2 == 0 else { return nil }
        return Data(stride(from: 0, to: digits.count, by: 2).map { UInt8(digits[$0] << 4 | digits[$0 + 1]) })
    }

    private static func quote(_ text: String) -> String {
        var result = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case _ where scalar.value < 0x20:
                let code = String(scalar.value, radix: 16)
                result += "\\u" + String(repeating: "0", count: 4 - code.count) + code
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result + "\""
    }

    private struct Parser {
        let bytes: [UInt8]
        var position = 0

        mutating func document() throws -> RojsonValue {
            let result = try value()
            skipSpace()
            guard position == bytes.count else { throw ParseError() }
            return result
        }

        private mutating func skipSpace() {
            while position < bytes.count, [0x20, 0x09, 0x0a, 0x0d].contains(bytes[position]) {
                position += 1
            }
        }

        private mutating func accept(_ byte: Character) -> Bool {
            skipSpace()
            guard position < bytes.count, bytes[position] == byte.asciiValue else { return false }
            position += 1
            return true
        }

        private mutating func expect(_ byte: Character) throws {
            guard accept(byte) else { throw ParseError() }
        }

        private mutating func value() throws -> RojsonValue {
            if accept("{") { return try object() }
            if accept("[") { return try array() }
            if accept("\"") { return .string(try string()) }
            let start = position
            while position < bytes.count, !Array(",]} \n\r\t".utf8).contains(bytes[position]) {
                position += 1
            }
            let word = String(decoding: bytes[start..<position], as: UTF8.self)
            switch word {
            case "null": return .null
            case "true": return .bool(true)
            case "false": return .bool(false)
            default: break
            }
            if let integer = Int64(word) { return .integer(integer) }
            if let integer = RojsonBigInt(word) { return .bigInteger(integer) }
            guard let number = Double(word) else { throw ParseError() }
            return .double(number)
        }

        private mutating func array() throws -> RojsonValue {
            var items: [RojsonValue] = []
            if accept("]") { return .array(items) }
            repeat {
                items.append(try value())
            } while accept(",")
            try expect("]")
            return .array(items)
        }

        private mutating func object() throws -> RojsonValue {
            var object = RojsonObject()
            if accept("}") { return .object(object) }
            repeat {
                try expect("\"")
                let name = try string()
                try expect(":")
                object[name] = try value()
            } while accept(",")
            try expect("}")
            if object.count == 1, let hex = object["$bytes"]?.stringValue, let data = MarkedJSON.bytes(hex: hex) {
                return .bytes(data)
            }
            if object.count == 1, let name = object["$float"]?.stringValue, let number = Double(name) {
                return .double(number)
            }
            return .object(object)
        }

        private mutating func string() throws -> String {
            var result: [UInt8] = []
            while position < bytes.count {
                let byte = bytes[position]
                position += 1
                if byte == 0x22 { return String(decoding: result, as: UTF8.self) }
                guard byte == 0x5c else {
                    result.append(byte)
                    continue
                }
                guard position < bytes.count else { break }
                let escape = bytes[position]
                position += 1
                switch Character(UnicodeScalar(escape)) {
                case "b": result.append(0x08)
                case "f": result.append(0x0c)
                case "n": result.append(0x0a)
                case "r": result.append(0x0d)
                case "t": result.append(0x09)
                case "u": result.append(contentsOf: String(try scalar()).utf8)
                default: result.append(escape)
                }
            }
            throw ParseError()
        }

        private mutating func scalar() throws -> Character {
            var code = try codeUnit()
            if code >= 0xd800, code < 0xdc00 {
                position += 2
                code = 0x10000 + (code - 0xd800) << 10 + (try codeUnit() - 0xdc00)
            }
            guard let scalar = UnicodeScalar(code) else { throw ParseError() }
            return Character(scalar)
        }

        private mutating func codeUnit() throws -> UInt32 {
            guard position + 4 <= bytes.count,
                  let code = UInt32(String(decoding: bytes[position..<position + 4], as: UTF8.self), radix: 16)
            else { throw ParseError() }
            position += 4
            return code
        }
    }
}
