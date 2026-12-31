import Foundation
import Rojson
import XCTest

final class HostileInputTests: XCTestCase {
    private struct Generator: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9e37_79b9_7f4a_7c15
            var z = state
            z = (z ^ z >> 30) &* 0xbf58_476d_1ce4_e5b9
            z = (z ^ z >> 27) &* 0x94d0_49bb_1331_11eb
            return z ^ z >> 31
        }
    }

    private struct Loose: Decodable {
        let a: Int?
        let b: [String]?
        let c: Date?
        let d: [String: Double]?
        let e: Decimal?
        let f: URL?
    }

    static func checksum(_ bytes: [UInt8]) -> [UInt8] {
        var crc = UInt32.max
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = crc >> 1 ^ (crc & 1 == 0 ? 0 : 0xedb8_8320) }
        }
        return (0..<4).map { UInt8(truncatingIfNeeded: ~crc >> UInt32($0 * 8)) }
    }

    static func document(_ body: [UInt8], version: UInt8 = 5) -> Data {
        let bytes = [0x52, 0x4f, 0x4a, version] + body
        return Data(bytes + checksum(bytes))
    }

    private let decoder = RojsonDecoder(maxValues: 100_000, maxBytes: 1_000_000)

    @discardableResult
    private func attempt(_ data: Data) -> Bool {
        var accepted = false
        do {
            _ = try decoder.decode(RojsonValue.self, from: data)
            accepted = true
        } catch {
            XCTAssertTrue(error is RojsonError, "\(error)")
        }
        _ = try? RojsonDecoder(fields: ["a", "c"], maxValues: 100_000, maxBytes: 1_000_000)
            .decode(RojsonValue.self, from: data)
        _ = try? decoder.decode([Loose].self, from: data)
        _ = try? decoder.decode([String: Loose].self, from: data)
        return accepted
    }

    private func value(_ depth: Int, _ generator: inout Generator) -> RojsonValue {
        switch Int.random(in: 0..<(depth > 3 ? 11 : 14), using: &generator) {
        case 0: return .null
        case 1: return .bool(.random(using: &generator))
        case 2: return .integer(.random(in: -9...9, using: &generator))
        case 3: return .integer(.random(in: .min ... .max, using: &generator))
        case 4: return .double(.random(in: 0...1, using: &generator))
        case 5: return .double(Double(Int.random(in: -999...999, using: &generator)) / 100)
        case 6: return .string(["", "größe", "🙂", "a\0b", "long text that repeats"].randomElement(using: &generator) ?? "")
        case 7: return .string("2026-0\(Int.random(in: 1...9, using: &generator))-11T10:20:30.123456-03:00")
        case 8: return .string("0f8fad5b-d9cb-469f-a165-70867728950\(Int.random(in: 0...9, using: &generator))")
        case 9: return .bytes(Data((0..<Int.random(in: 0...9, using: &generator)).map { UInt8($0) }))
        case 10: return .bigInteger(RojsonBigInt("1" + String(repeating: "7", count: 30)) ?? 0)
        case 11, 12:
            let sample = value(depth + 1, &generator)
            let isUniform = Bool.random(using: &generator)
            return .array((0..<Int.random(in: 0...20, using: &generator)).map { _ in
                isUniform ? sample : value(depth + 1, &generator)
            })
        default:
            var object = RojsonObject()
            let isWide = Int.random(in: 0..<10, using: &generator) == 0
            for name in isWide ? (0..<50).map({ "k\($0)" }) : ["a", "b", "c", "d", "e", "f"]
            where Int.random(in: 0..<4, using: &generator) > 0 {
                object[name] = value(depth + 1, &generator)
            }
            return .object(object)
        }
    }

    private func sample(_ generator: inout Generator) -> RojsonValue {
        .array((0..<Int.random(in: 1...30, using: &generator)).map { _ in
            .object(RojsonObject(["a", "b", "c", "d", "e", "f"].map { ($0, value(1, &generator)) }))
        })
    }

    func testRandomValuesRoundTrip() throws {
        var generator = Generator(state: 1)
        for _ in 0..<400 {
            let expected = Bool.random(using: &generator) ? sample(&generator) : value(0, &generator)
            for compresses in [true, false] {
                let data = try RojsonEncoder(compresses: compresses).encode(expected)
                assertSame(try RojsonDecoder().decode(RojsonValue.self, from: data), expected)
            }
        }
    }

    func testMutatedDocuments() throws {
        var generator = Generator(state: 2)
        var accepted = 0
        for _ in 0..<250 {
            let original = try RojsonEncoder(compresses: false).encode(sample(&generator))
            for _ in 0..<20 {
                var bytes = [UInt8](original.dropLast(4))
                for _ in 0..<Int.random(in: 1...4, using: &generator) {
                    let position = Int.random(in: 4..<bytes.count, using: &generator)
                    switch Int.random(in: 0..<5, using: &generator) {
                    case 0 where bytes.count > 6: bytes.remove(at: position)
                    case 1: bytes.insert(.random(in: 0...255, using: &generator), at: position)
                    case 2: bytes[position] = [0, 1, 0x7f, 0x80, 0xff].randomElement(using: &generator) ?? 0
                    default: bytes[position] = .random(in: 0...255, using: &generator)
                    }
                }
                if attempt(Self.document(Array(bytes[4...]))) { accepted += 1 }
            }
        }
        XCTAssertGreaterThan(accepted, 100)
    }

    func testMutatedCompressedDocuments() throws {
        var generator = Generator(state: 3)
        let rows = (0..<300).map { ["a": RojsonValue.integer($0), "b": .string("text \($0 % 7) repeated \($0)")] }
        let original = [UInt8](try RojsonEncoder().encode(rows))
        XCTAssertEqual(original[3], 0x85)
        for _ in 0..<2000 {
            var body = Array(original[4..<original.count - 4])
            body[Int.random(in: 0..<body.count, using: &generator)] = .random(in: 0...255, using: &generator)
            attempt(Self.document(body, version: 0x85))
        }
    }

    func testTruncatedDocuments() throws {
        var generator = Generator(state: 4)
        for compresses in [true, false] {
            let original = [UInt8](try RojsonEncoder(compresses: compresses).encode(sample(&generator)))
            for size in 0..<original.count {
                XCTAssertThrowsError(try RojsonDecoder().decode(RojsonValue.self, from: Data(original[..<size])))
                if size > 4, size < original.count - 4 {
                    XCTAssertFalse(attempt(Self.document(Array(original[4..<size]), version: original[3])))
                }
            }
        }
    }

    func testRandomBytes() {
        var generator = Generator(state: 5)
        for _ in 0..<20_000 {
            let size = Int.random(in: 1...40, using: &generator)
            attempt(Self.document((0..<size).map { _ in
                Bool.random(using: &generator) ? .random(in: 0...16, using: &generator) : .random(in: 0...255, using: &generator)
            }))
        }
    }

    func testDeclaredSizesAreNotTrusted() {
        let huge: [UInt8] = [0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01]
        let large: [UInt8] = [0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x7f]
        for size in [huge, large, [0xff, 0xff, 0xff, 0xff, 0x07], [0x80, 0x80, 0x80, 0x80, 0x10]] {
            for kind: UInt8 in 0...15 {
                XCTAssertFalse(attempt(Self.document([7] + size + [kind])))
                XCTAssertEqual(attempt(Self.document([kind] + size)), kind == 1)
                XCTAssertFalse(attempt(Self.document([7, 2, kind] + size)))
                XCTAssertFalse(attempt(Self.document([7, 2, kind, 0] + size + size)))
                XCTAssertFalse(attempt(Self.document([8, 0x61, 0x10 | kind] + size)))
            }
            XCTAssertFalse(attempt(Self.document(size + [3, 0], version: 0x85)))
        }
    }

    func testRepeatedReferencesCount() {
        let count: [UInt8] = [0x80, 0x80, 0x80, 0x01]
        let start = Date()
        for kind: UInt8 in 0...15 {
            attempt(Self.document([7] + count + [kind, 0, 0, 0, 0, 0]))
            attempt(Self.document([7] + count + [5, 1, kind, 0, 0, 0, 0]))
        }
        var nested: [UInt8] = []
        for _ in 0..<60 { nested += [9, 1, 0] }
        attempt(Self.document([7] + [0xa0, 0x8d, 0x06] + nested + [0]))
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
    }

    func testLongNamesAreChargedForEachUse() throws {
        let rows = 64_000
        let count: [UInt8] = [0x80, 0xf4, 0x03]
        for size in [65, 65_536, 1 << 20] {
            let name = [UInt8](repeating: 0x61, count: size)
            let sized = [UInt8(size & 127 | 128), UInt8(size >> 7 & 127 | 128), UInt8(size >> 14)] + name
            let object = Self.document([7] + count + [8, 1] + sized + [0])
            let repeated = Self.document([7] + count + [13, 1] + [UInt8](repeating: 0xff, count: rows / 8)
                + [5, 1, 4] + sized + [0, 0])
            let start = Date()
            for document in [object, repeated] {
                for decoder in [RojsonDecoder(maxBytes: 4_000_000), RojsonDecoder(fields: ["b"], maxBytes: 4_000_000)] {
                    XCTAssertThrowsError(try decoder.decode([[String: Int?]].self, from: document)) {
                        XCTAssertEqual($0 as? RojsonError, .limitExceeded("field names too long"))
                    }
                }
                if size == 65 {
                    let decoded = try RojsonDecoder(maxBytes: rows * size).decode([[String: Int?]].self, from: document)
                    XCTAssertEqual(decoded.count, rows)
                }
            }
            XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        }
        let single = RojsonValue.object(RojsonObject([(String(repeating: "a", count: 5000), .integer(1))]))
        let data = try RojsonEncoder(compresses: false).encode(single)
        XCTAssertEqual(try RojsonDecoder(maxBytes: 0).decode(RojsonValue.self, from: data), single)
    }

    func testDepthLimitOnSmallStack() throws {
        let lists = { @Sendable (depth: Int) in Self.document([UInt8](repeating: 7, count: depth * 2).enumerated().map {
            $0.offset % 2 == 0 ? 7 : 1
        } + [0]) }
        let objects = { @Sendable (depth: Int) in
            Self.document((0..<depth).flatMap { _ -> [UInt8] in [8, 0x61] } + [0] + [UInt8](repeating: 0x1f, count: depth))
        }
        let outcome = Outcome()
        let thread = Thread {
            do {
                for make in [lists, objects] {
                    let value = try RojsonDecoder().decode(RojsonValue.self, from: make(128))
                    let copy = try RojsonDecoder().decode(RojsonValue.self, from: RojsonEncoder().encode(value))
                    if copy != value { outcome.failure = "different copy" }
                    for depth in [129, 1000, 100_000]
                    where (try? RojsonDecoder().decode(RojsonValue.self, from: make(depth))) != nil {
                        outcome.failure = "accepted \(depth) levels"
                    }
                }
            } catch {
                outcome.failure = "\(error)"
            }
            outcome.finished.signal()
        }
        thread.stackSize = 512 * 1024
        thread.start()
        outcome.finished.wait()
        XCTAssertNil(outcome.failure)
    }

    private final class Outcome: @unchecked Sendable {
        let finished = DispatchSemaphore(value: 0)
        var failure: String?
    }
}
