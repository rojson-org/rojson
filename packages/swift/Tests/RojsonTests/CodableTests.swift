import Foundation
import Rojson
import XCTest

final class CodableTests: XCTestCase {
    enum State: String, Codable { case open, closed }

    struct Client: Codable, Equatable {
        var name: String
        var id: UUID
        var site: URL?
    }

    struct Order: Codable, Equatable {
        var id: Int
        var client: Client
        var total: Double
        var price: Decimal
        var state: State
        var tags: [String]
        var createdAt: Date
        var photo: Data
        var note: String?
        var counts: [String: UInt8]
    }

    private func order(_ i: Int) -> Order {
        Order(
            id: i, client: Client(name: "Client \(i % 7)", id: UUID(), site: URL(string: "https://example.com/\(i % 3)")),
            total: Double(i) / 4, price: Decimal(i) / 100, state: i % 3 == 0 ? .open : .closed,
            tags: i % 2 == 0 ? [] : ["a", "b\(i)"], createdAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(i) / 8),
            photo: Data([UInt8(i % 256), 0, 255]), note: i % 5 == 0 ? "note" : nil, counts: i % 4 == 0 ? ["x": 1] : [:]
        )
    }

    private func roundTrip<T: Codable>(_ value: T, compresses: Bool = true) throws -> T {
        try RojsonDecoder().decode(T.self, from: RojsonEncoder(compresses: compresses).encode(value))
    }

    private func untyped<T: Encodable>(_ value: T) throws -> RojsonValue {
        try RojsonDecoder().decode(RojsonValue.self, from: RojsonEncoder().encode(value))
    }

    func testStructs() throws {
        for count in [0, 1, 2, 20, 3000] {
            let orders = (0..<count).map(order)
            XCTAssertEqual(try roundTrip(orders), orders)
            XCTAssertEqual(try roundTrip(orders, compresses: false), orders)
        }
    }

    func testPartialReading() throws {
        struct Total: Decodable, Equatable { let total: Double }
        let orders = (0..<3000).map(order)
        let data = try RojsonEncoder().encode(orders)
        let expected = orders.map { Total(total: $0.total) }
        XCTAssertEqual(try RojsonDecoder(fields: ["total"]).decode([Total].self, from: data), expected)
        XCTAssertEqual(try RojsonDecoder().decode([Total].self, from: data), expected)
        let empty = try RojsonDecoder(fields: ["other"]).decode(RojsonValue.self, from: data)
        XCTAssertEqual(empty, .array(Array(repeating: [:], count: 3000)))
    }

    func testPartialReadingOfMaps() throws {
        let map = Dictionary(uniqueKeysWithValues: (0..<500).map { ("k\($0)", $0) })
        let data = try RojsonEncoder().encode(map)
        XCTAssertEqual(try RojsonDecoder(fields: ["k7", "none"]).decode([String: Int].self, from: data), ["k7": 7])
        XCTAssertEqual(try RojsonDecoder().decode([String: Int].self, from: data), map)
    }

    func testScalars() throws {
        XCTAssertEqual(try roundTrip([Int64.min, .max, 0]), [Int64.min, .max, 0])
        XCTAssertEqual(try roundTrip([UInt64.max, 0]), [UInt64.max, 0])
        XCTAssertEqual(try roundTrip([Int8.min, .max]), [Int8.min, .max])
        XCTAssertEqual(try roundTrip([true, false, nil]), [true, false, nil])
        XCTAssertEqual(try roundTrip([Float.pi, 1.5]), [Float.pi, 1.5])
        XCTAssertEqual(try roundTrip("größe 🙂\0"), "größe 🙂\0")
        XCTAssertEqual(try roundTrip([Data(), Data([1])]), [Data(), Data([1])])
        XCTAssertEqual(try roundTrip([String: Int]()), [:])
        XCTAssertEqual(try roundTrip(Int?.none), nil)
        XCTAssertEqual(try roundTrip([1: "a", 2: "b"]), [1: "a", 2: "b"])
        XCTAssertEqual(try roundTrip([Decimal(string: "12345678901234567890123")]), [Decimal(string: "12345678901234567890123")])
        XCTAssertThrowsError(try RojsonEncoder().encode(Decimal(string: "0.12345678901234567890123")))
    }

    func testNumberConversions() throws {
        XCTAssertEqual(try RojsonDecoder().decode([Double].self, from: RojsonEncoder().encode([1, 2])), [1, 2])
        XCTAssertEqual(try RojsonDecoder().decode([Int].self, from: RojsonEncoder().encode([1.0, 2.0])), [1, 2])
        let cases: [(RojsonValue, any Decodable.Type)] = [(RojsonValue.integer(9_007_199_254_740_993), Double.self),
                              (.integer(300), UInt8.self), (.integer(-1), UInt64.self), (.double(1.5), Int.self),
                              (.double(.nan), Int.self), (.double(.infinity), Int64.self), (.double(1e300), Int.self),
                              (.double(1e300), Float.self), (.string("x"), Int.self), (.null, Int.self),
                              (.string("2026-01-01"), Date.self), (.string("x"), UUID.self), (.integer(1), String.self),
                              (.bigInteger(RojsonBigInt(UInt64.max)), Double.self), (.bool(true), Int.self),
                              (.double(.nan), Decimal.self), ([], [String: Int].self), ([:], [Int].self)]
        for (value, type) in cases {
            let data = try RojsonEncoder().encode(value)
            XCTAssertThrowsError(try decode(type, data), "\(value) as \(type)") { XCTAssertTrue($0 is DecodingError) }
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        try RojsonDecoder().decode(type, from: data)
    }

    func testDates() throws {
        let formatter = ISO8601DateFormatter()
        for text in ["2026-12-30T11:59:00Z", "1969-12-31T23:59:59Z", "0001-01-01T00:00:00Z", "9999-12-31T23:59:59Z",
                     "2024-02-29T00:00:00-03:00", "2000-02-29T12:00:00+05:45"] {
            for list in [[text], [text, "2026-01-01T00:00:00.5+01:00"]] {
                let dates = try RojsonDecoder().decode([Date].self, from: RojsonEncoder().encode(list))
                if text.hasPrefix("2") { XCTAssertEqual(dates[0], formatter.date(from: text), text) }
                XCTAssertEqual(try roundTrip(dates), dates)
            }
        }
        XCTAssertEqual(try untyped(Date(timeIntervalSince1970: 0)), "1970-01-01T00:00:00Z")
        XCTAssertEqual(try untyped(Date(timeIntervalSince1970: 0.123)), "1970-01-01T00:00:00.123000Z")
        XCTAssertEqual(try untyped(Date(timeIntervalSince1970: -0.25)), "1969-12-31T23:59:59.750000Z")
        XCTAssertEqual(try roundTrip([Date.distantPast, .distantFuture]), [.distantPast, .distantFuture])
        let now = Date()
        XCTAssertEqual(try roundTrip(now).timeIntervalSince(now), 0, accuracy: 0.000_001)
        for bad in [Double.infinity, -.infinity, .nan, 1e300, -1e300, 253_402_300_800, 253_402_300_799.9999999] {
            XCTAssertThrowsError(try RojsonEncoder().encode(Date(timeIntervalSince1970: bad)), "\(bad)")
        }
    }

    func testNamesAreComparedByteByByte() throws {
        let object: RojsonObject = ["\u{e9}": 1, "e\u{301}": 2]
        XCTAssertEqual(object.count, 2)
        assertSame(try untyped(RojsonValue.object(object)), .object(object))
        let texts = (0..<50).flatMap { _ in ["\u{e9}\u{e9}\u{e9}\u{e9}", "e\u{301}e\u{301}e\u{301}e\u{301}"] }
        XCTAssertEqual(try roundTrip(texts).map { $0.utf8.count }, texts.map { $0.utf8.count })
    }

    func testNamesNeverShareAKey() throws {
        let data = try RojsonEncoder().encode(["\u{e9}": 1, "e\u{301}": 2] as RojsonValue)
        XCTAssertThrowsError(try decode([String: Int].self, data)) { XCTAssertTrue($0 is DecodingError) }
        let numbers = try RojsonEncoder().encode([["1": 1, "01": 2]])
        XCTAssertThrowsError(try decode([[Int: Int]].self, numbers)) { XCTAssertTrue($0 is DecodingError) }
        XCTAssertEqual(try decode([[String: Int]].self, numbers), [["1": 1, "01": 2]])
        struct Accent: Decodable, Equatable {
            enum Key: String, CodingKey { case value = "\u{e9}" }
            let value: Int

            init(from decoder: Decoder) throws {
                value = try decoder.container(keyedBy: Key.self).decode(Int.self, forKey: .value)
            }
        }
        XCTAssertEqual(try decode(Accent.self, data).value, 1)
    }

    func testDefaultLimitsFollowTheInputSize() throws {
        let repeated = try RojsonEncoder(compresses: false).encode([Int?](repeating: nil, count: 300_000))
        XCTAssertLessThan(repeated.count, 20)
        XCTAssertThrowsError(try decode([Int?].self, repeated)) {
            XCTAssertEqual($0 as? RojsonError, .limitExceeded("too many values"))
        }
        XCTAssertEqual(try RojsonDecoder(maxValues: 300_001).decode([Int?].self, from: repeated).count, 300_000)
        let zeros = try RojsonEncoder().encode(Data(count: 30 << 20))
        XCTAssertThrowsError(try decode(Data.self, zeros)) {
            XCTAssertEqual($0 as? RojsonError, .limitExceeded("too many decompressed bytes"))
        }
        XCTAssertEqual(try RojsonDecoder(maxBytes: 31 << 20).decode(Data.self, from: zeros).count, 30 << 20)
    }

    func testNestedContainersInAnyOrder() throws {
        struct Interleaved: Encodable {
            enum Key: String, CodingKey { case a, b, list }

            func encode(to encoder: Encoder) throws {
                var root = encoder.container(keyedBy: Key.self)
                var a = root.nestedContainer(keyedBy: Key.self, forKey: .a)
                try root.encode(1, forKey: .b)
                var list = root.nestedUnkeyedContainer(forKey: .list)
                var first = list.nestedContainer(keyedBy: Key.self)
                var second = list.nestedUnkeyedContainer()
                try list.encode("end")
                try second.encode(2)
                try first.encode(3, forKey: .a)
                try a.encode("x", forKey: .a)
                try root.encode(4, forKey: .b)
            }
        }
        let expected: RojsonValue = ["a": ["a": "x"], "b": 4, "list": [["a": 3], [2], "end"]]
        XCTAssertEqual(try untyped([Interleaved(), Interleaved()]), [expected, expected])
    }

    func testFailedValuesLeaveNothingBehind() throws {
        struct Broken: Encodable {
            struct Failure: Error {}
            enum Key: String, CodingKey { case a, b }

            func encode(to encoder: Encoder) throws {
                var container = encoder.container(keyedBy: Key.self)
                try container.encode([1, 2], forKey: .a)
                throw Failure()
            }
        }
        struct Outer: Encodable {
            enum Key: String, CodingKey { case a, b, c }

            func encode(to encoder: Encoder) throws {
                var container = encoder.container(keyedBy: Key.self)
                try? container.encode(Broken(), forKey: .a)
                try container.encode("kept", forKey: .b)
                try container.encode(["old"], forKey: .c)
                try? container.encode([Broken()], forKey: .c)
                var list = container.nestedUnkeyedContainer(forKey: .a)
                try list.encode(1)
                try? list.encode(Broken())
                try list.encode(2)
            }
        }
        XCTAssertEqual(try untyped([Outer(), Outer()]), [["b": "kept", "a": [1, 2]], ["b": "kept", "a": [1, 2]]])
    }

    func testClassesWithSuperEncoder() throws {
        class Base: Codable { var x = 1 }
        final class Derived: Base {
            var y = 2
            enum Key: String, CodingKey { case y }

            override init() { super.init() }

            required init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: Key.self)
                y = try container.decode(Int.self, forKey: .y)
                try super.init(from: container.superDecoder())
            }

            override func encode(to encoder: Encoder) throws {
                var container = encoder.container(keyedBy: Key.self)
                try container.encode(y, forKey: .y)
                try super.encode(to: container.superEncoder())
            }
        }
        let value = Derived()
        (value.x, value.y) = (10, 20)
        let copy = try roundTrip(value)
        XCTAssertEqual([copy.x, copy.y], [10, 20])
        XCTAssertEqual(try untyped(value), ["y": 20, "super": ["x": 10]])
    }

    func testCyclesAreRejected() {
        final class Node: Encodable { var next: Node? }
        let node = Node()
        node.next = node
        XCTAssertThrowsError(try RojsonEncoder().encode(node)) { XCTAssertTrue($0 is RojsonError) }
        var deep: RojsonValue = []
        for _ in 0..<300 { deep = [deep] }
        XCTAssertThrowsError(try RojsonEncoder().encode(deep)) { XCTAssertTrue($0 is RojsonError) }
    }

    func testUntypedValuesInsideOtherCoders() throws {
        let value: RojsonValue = ["a": [1, 2.5, "x", nil, true], "b": .bigInteger(RojsonBigInt(UInt64.max))]
        let json = try JSONEncoder().encode(value)
        XCTAssertEqual(try JSONDecoder().decode(RojsonValue.self, from: json), value)
        XCTAssertEqual(value["a"]?[2]?.stringValue, "x")
        XCTAssertNil(value["a"]?[9])
        XCTAssertNil(value["c"])
    }

    func testBigIntegers() throws {
        XCTAssertNil(RojsonBigInt("007"))
        XCTAssertNil(RojsonBigInt("-0"))
        XCTAssertNil(RojsonBigInt(""))
        XCTAssertNil(RojsonBigInt("-"))
        XCTAssertNil(RojsonBigInt(String(repeating: "9", count: 4301)))
        let huge = try XCTUnwrap(RojsonBigInt("-" + String(repeating: "9", count: 4299)))
        XCTAssertEqual(try roundTrip([huge, 5]), [huge, 5])
        XCTAssertEqual(try untyped([RojsonBigInt(7)]), [7])
    }

    func testRepetitionIsCheap() throws {
        let ids = (1000..<101_000).map { ["id": $0] }
        XCTAssertLessThan(try RojsonEncoder(compresses: false).encode(ids).count, 40)
        let photo = Data((0..<200_000).map { _ in UInt8.random(in: 0...255) })
        XCTAssertLessThan(try RojsonEncoder().encode(["photo": photo]).count, 200_100)
    }

    func testManyDifferentFields() throws {
        let count = 5000
        let different = (0..<count).map { ["k\($0)": $0] }
        let first = [Dictionary(uniqueKeysWithValues: (0..<count).map { ("k\($0)", $0) })]
            + [[String: Int]](repeating: ["a": 1], count: 2 * count)
        for value in [different, first] {
            let data = try RojsonEncoder(compresses: false).encode(value)
            XCTAssertLessThan(data.count, 200_000)
            XCTAssertEqual(try decode([[String: Int]].self, data), value)
        }
    }

    func testStream() throws {
        let orders = (0..<2500).map(order)
        var stream = Data()
        let writer = try RojsonStreamWriter { stream.append($0) }
        for order in orders[..<1500] { try writer.write(order) }
        try writer.flush()
        let appender = try RojsonStreamWriter(appending: true, recordsPerBlock: 300) { stream.append($0) }
        for order in orders[1500...] { try appender.write(order) }
        try appender.flush()
        for size in [1, 777, Int.max] {
            XCTAssertEqual(try read(stream, size), orders)
        }
        XCTAssertThrowsError(try RojsonDecoder().decode([Order].self, from: stream))
        XCTAssertThrowsError(try read(stream.dropLast(), 100)) { XCTAssertTrue($0 is RojsonError) }
        XCTAssertThrowsError(try read(stream.prefix(3), 100)) { XCTAssertTrue($0 is RojsonError) }
        XCTAssertThrowsError(try read(stream, 100, maxBytes: 500)) { XCTAssertTrue($0 is RojsonError) }
        let endless = Data("ROJS".utf8) + Data([0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 1])
        XCTAssertThrowsError(try read(endless, 100)) { XCTAssertTrue($0 is RojsonError) }
        XCTAssertEqual(try read(Data("ROJS".utf8), 100), [])
    }

    private func read(_ stream: Data, _ size: Int, maxBytes: Int = 1 << 30) throws -> [Order] {
        var rest = stream[...]
        let reader = RojsonStreamReader(Order.self, decoder: RojsonDecoder(maxBytes: maxBytes)) {
            let part = rest.prefix(min(size, $0))
            rest = rest.dropFirst(part.count)
            return part
        }
        var orders: [Order] = []
        while let order = try reader.next() { orders.append(order) }
        return orders
    }

    func testFileStream() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        for appending in [false, true] {
            let file = try FileHandle(forUpdating: url)
            let writer = try RojsonStreamWriter(file: file, appending: appending)
            for i in 0..<10 { try writer.write(i) }
            try writer.flush()
            try file.close()
        }
        let reader = RojsonStreamReader(Int.self, file: try FileHandle(forReadingFrom: url))
        var values: [Int] = []
        while let value = try reader.next() { values.append(value) }
        XCTAssertEqual(values, Array(0..<10) + Array(0..<10))
    }

    func testAsyncStream() async throws {
        var stream = Data()
        let writer = try RojsonStreamWriter(recordsPerBlock: 7) { stream.append($0) }
        for i in 0..<50 { try writer.write(["i": i]) }
        try writer.flush()
        let bytes = AsyncStream<UInt8> { continuation in
            for byte in stream { continuation.yield(byte) }
            continuation.finish()
        }
        var values: [Int?] = []
        for try await record in RojsonAsyncRecords([String: Int].self, from: bytes) { values.append(record["i"]) }
        XCTAssertEqual(values, Array(0..<50))
    }
}
