enum UTF8Check {
    enum Result {
        case ascii
        case unicode
        case invalid
    }

    static func scan(_ bytes: UnsafeBufferPointer<UInt8>) -> Result {
        guard let base = bytes.baseAddress else { return .ascii }
        let raw = UnsafeRawPointer(base)
        let end = bytes.count
        var i = 0
        var result = Result.ascii
        while i < end {
            while end - i >= 8, raw.loadUnaligned(fromByteOffset: i, as: UInt64.self) & 0x8080_8080_8080_8080 == 0 {
                i += 8
            }
            guard i < end else { break }
            let lead = base[i]
            if lead < 0x80 {
                i += 1
                continue
            }
            let length = sequenceLength(lead)
            guard length > 0, end - i >= length, isValidSecond(base[i + 1], after: lead) else { return .invalid }
            var k = 2
            while k < length {
                guard base[i + k] & 0xc0 == 0x80 else { return .invalid }
                k += 1
            }
            result = .unicode
            i += length
        }
        return result
    }

    private static func sequenceLength(_ lead: UInt8) -> Int {
        switch lead {
        case 0xc2...0xdf: return 2
        case 0xe0...0xef: return 3
        case 0xf0...0xf4: return 4
        default: return 0
        }
    }

    private static func isValidSecond(_ byte: UInt8, after lead: UInt8) -> Bool {
        switch lead {
        case 0xe0: return byte >= 0xa0 && byte <= 0xbf
        case 0xed: return byte >= 0x80 && byte <= 0x9f
        case 0xf0: return byte >= 0x90 && byte <= 0xbf
        case 0xf4: return byte >= 0x80 && byte <= 0x8f
        default: return byte & 0xc0 == 0x80
        }
    }
}
