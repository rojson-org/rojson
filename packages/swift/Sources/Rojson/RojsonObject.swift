/// The fields of an object, in the order in which they were added.
///
/// Names are compared byte by byte, so two names that only look the same stay apart.
public struct RojsonObject: Sendable {
    private var table: NameTable
    private var slots: [RojsonValue]

    /// Creates an object without fields.
    public init() {
        table = NameTable([])
        slots = []
    }

    /// Creates an object from pairs of name and value. The last value of a repeated name is kept.
    public init<S: Sequence>(_ fields: S) where S.Element == (String, RojsonValue) {
        self.init()
        for (name, value) in fields {
            self[name] = value
        }
    }

    init(table: NameTable, values: [RojsonValue]) {
        self.table = table
        slots = values
    }

    /// The names of the fields.
    public var names: [String] { table.names }

    /// The values of the fields, in the same order as `names`.
    public var values: [RojsonValue] { slots }

    /// The value of a field, or `nil` if the object does not have it. Assign `nil` to remove a field.
    public subscript(name: String) -> RojsonValue? {
        get {
            guard let position = table.position(of: name) else { return nil }
            return slots[position]
        }
        set {
            if let position = table.position(of: name) {
                if let newValue {
                    slots[position] = newValue
                } else {
                    slots.remove(at: position)
                    var names = table.names
                    names.remove(at: position)
                    table = NameTable(names)
                }
            } else if let newValue {
                if !isKnownUniquelyReferenced(&table) {
                    table = NameTable(table.names)
                }
                table.append(name)
                slots.append(newValue)
            }
        }
    }
}

extension RojsonObject: Sequence {
    /// How many fields the object has.
    public var count: Int { slots.count }

    /// Whether the object has no fields.
    public var isEmpty: Bool { slots.isEmpty }

    public var underestimatedCount: Int { slots.count }

    public func makeIterator() -> AnyIterator<(name: String, value: RojsonValue)> {
        var pairs = zip(table.names, slots).makeIterator()
        return AnyIterator {
            pairs.next().map { (name: $0.0, value: $0.1) }
        }
    }
}

extension RojsonObject: Equatable {
    /// Two objects are equal when they have the same fields, in any order.
    public static func == (a: RojsonObject, b: RojsonObject) -> Bool {
        a.count == b.count && a.allSatisfy { b[$0.name] == $0.value }
    }
}

extension RojsonObject: ExpressibleByDictionaryLiteral {
    public init(dictionaryLiteral elements: (String, RojsonValue)...) {
        self.init(elements)
    }
}

final class NameTable: @unchecked Sendable {
    private static let maxLinear = 8

    private(set) var names: [String]
    private var positions: [ExactKey: Int] = [:]

    init(_ names: [String]) {
        self.names = names
        if names.count > Self.maxLinear { index() }
    }

    func position(of name: String) -> Int? {
        if names.count > Self.maxLinear { return positions[ExactKey(name)] }
        return names.firstIndex { $0.isIdentical(to: name) }
    }

    func append(_ name: String) {
        names.append(name)
        if names.count == Self.maxLinear + 1 {
            index()
        } else if names.count > Self.maxLinear {
            positions[ExactKey(name)] = names.count - 1
        }
    }

    private func index() {
        positions.reserveCapacity(names.count)
        for (position, name) in names.enumerated() {
            positions[ExactKey(name)] = position
        }
    }
}
