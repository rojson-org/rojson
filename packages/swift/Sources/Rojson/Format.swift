enum Kind {
    static let null: UInt8 = 0
    static let integer: UInt8 = 1
    static let double: UInt8 = 2
    static let decimal: UInt8 = 3
    static let text: UInt8 = 4
    static let dictionary: UInt8 = 5
    static let bool: UInt8 = 6
    static let list: UInt8 = 7
    static let object: UInt8 = 8
    static let mixed: UInt8 = 9
    static let bigInteger: UInt8 = 10
    static let date: UInt8 = 11
    static let uuid: UInt8 = 12
    static let map: UInt8 = 13
    static let bytes: UInt8 = 14
    static let records: UInt8 = 15

    static func isScalar(_ kind: UInt8) -> Bool {
        switch kind {
        case integer, double, decimal, text, bigInteger, date, uuid, bytes: return true
        default: return false
        }
    }

    static func isTextual(_ kind: UInt8) -> Bool {
        switch kind {
        case text, dictionary, date, uuid: return true
        default: return false
        }
    }
}

enum Flag {
    static let hasNulls: UInt8 = 0x10
    static let hasAbsent: UInt8 = 0x20
    static let hasSize: UInt8 = 0x40
    static let deflated: UInt8 = 0x80
}

enum RecordMark {
    static let deflated: UInt8 = 0x0f
    static let hasSize: UInt8 = 0x10
    static let end: UInt8 = 0x1f
}

enum Format {
    static let magic: [UInt8] = [0x52, 0x4f, 0x4a]
    static let streamMagic: [UInt8] = [0x52, 0x4f, 0x4a, 0x53]
    static let version: UInt8 = 5
    static let headerSize = 4
    static let checksumSize = 4
    static let zeroTerminated: UInt8 = 3
    static let maxDepth = 128
    static let maxDigits = 4300
    static let maxScale = 9
    static let maxSize = Int(Int32.max) - 16
    static let safeInteger: Int64 = 9_007_199_254_740_991
    static let powersOfTen: [Double] = [1, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9]
}

enum Limits {
    static let maxBytes = 1 << 30
    static let freeNameSize = 64
    private static let maxValues = 50_000_000

    static func values(documentSize size: Int) -> Int {
        size >= maxValues / 8 ? maxValues : min(maxValues, 262_144 + 8 * size)
    }

    static func bytes(documentSize size: Int) -> Int {
        size >= maxBytes / 64 ? maxBytes : min(maxBytes, (16 << 20) + 64 * size)
    }
}
