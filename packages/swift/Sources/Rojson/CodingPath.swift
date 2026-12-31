final class CodingPath {
    static let maxShown = 256

    private let parent: CodingPath?
    private let key: CodingKey

    init(_ parent: CodingPath?, _ key: CodingKey) {
        self.parent = parent
        self.key = key
    }

    static func keys(_ path: CodingPath?) -> [CodingKey] {
        var keys: [CodingKey] = []
        var current = path
        while let node = current, keys.count < maxShown {
            keys.append(node.key)
            current = node.parent
        }
        return keys.reversed()
    }
}

@inline(__always)
func identity<Source, Target>(_ value: Source, as type: Target.Type) -> Target? {
    guard Source.self == Target.self else { return nil }
    return withUnsafePointer(to: value) {
        UnsafeRawPointer($0).assumingMemoryBound(to: Target.self).pointee
    }
}
