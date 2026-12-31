import Foundation

struct ByteList {
    private(set) var bytes: [UInt8] = []
    private(set) var ends: [Int] = []

    var count: Int { ends.count }

    func range(_ position: Int) -> Range<Int> {
        (position == 0 ? 0 : ends[position - 1])..<ends[position]
    }

    func length(_ position: Int) -> Int {
        range(position).count
    }

    func string(_ position: Int) -> String {
        String(decoding: bytes[range(position)], as: UTF8.self)
    }

    mutating func append(_ text: String) {
        let copied: Void? = text.utf8.withContiguousStorageIfAvailable { bytes.append(contentsOf: $0) }
        if copied == nil { bytes.append(contentsOf: text.utf8) }
        ends.append(bytes.count)
    }

    mutating func append(_ data: Data) {
        bytes.append(contentsOf: data)
        ends.append(bytes.count)
    }

    mutating func append(_ slice: ArraySlice<UInt8>) {
        bytes.append(contentsOf: slice)
        ends.append(bytes.count)
    }

    mutating func removeLast() {
        guard ends.popLast() != nil else { return }
        bytes.removeLast(bytes.count - (ends.last ?? 0))
    }
}
