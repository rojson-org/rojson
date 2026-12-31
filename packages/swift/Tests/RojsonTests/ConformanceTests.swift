import Foundation
import TestSupport
import Rojson
import XCTest

final class ConformanceTests: XCTestCase {
    private struct Kit: Decodable {
        struct Valid: Decodable {
            let name: String
            let json: String
            let hex: String
        }

        struct Invalid: Decodable {
            let name: String
            let hex: String
        }

        let valid: [Valid]
        let invalid: [Invalid]
    }

    private func kit() throws -> Kit {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../..")
        return try JSONDecoder().decode(Kit.self, from: Data(contentsOf: root.appendingPathComponent("spec/conformance.json")))
    }

    func testValidDocuments() throws {
        let cases = try kit().valid
        XCTAssertFalse(cases.isEmpty)
        for example in cases {
            let expected = try MarkedJSON.parse(example.json)
            let bytes = try XCTUnwrap(MarkedJSON.bytes(hex: example.hex))
            assertSame(try RojsonDecoder().decode(RojsonValue.self, from: bytes), expected, example.name)
            for compresses in [true, false] {
                let written = try RojsonEncoder(compresses: compresses).encode(expected)
                assertSame(try RojsonDecoder().decode(RojsonValue.self, from: written), expected, example.name)
            }
        }
    }

    func testInvalidDocuments() throws {
        let cases = try kit().invalid
        XCTAssertFalse(cases.isEmpty)
        for example in cases {
            let bytes = try XCTUnwrap(MarkedJSON.bytes(hex: example.hex))
            XCTAssertThrowsError(try RojsonDecoder().decode(RojsonValue.self, from: bytes), example.name) {
                XCTAssertTrue($0 is RojsonError, "\(example.name): \($0)")
            }
        }
    }
}

func assertSame(
    _ a: RojsonValue, _ b: RojsonValue, _ message: String = "", file: StaticString = #filePath, line: UInt = #line
) {
    XCTAssertTrue(isSame(a, b), "\(message): \(MarkedJSON.write(a).prefix(300))", file: file, line: line)
}

func isSame(_ a: RojsonValue, _ b: RojsonValue) -> Bool {
    switch (a, b) {
    case (.double(let a), .double(let b)): return a.isNaN ? b.isNaN : a.bitPattern == b.bitPattern
    case (.string(let a), .string(let b)): return Array(a.utf8) == Array(b.utf8)
    case (.array(let a), .array(let b)): return a.count == b.count && zip(a, b).allSatisfy(isSame)
    case (.object(let a), .object(let b)):
        return a.count == b.count && a.allSatisfy { name, value in b[name].map { isSame(value, $0) } ?? false }
    default: return a == b
    }
}
