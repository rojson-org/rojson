import Foundation

struct DateLayout: Equatable {
    static let spaceSeparator: UInt8 = 4
    static let omitsZeroFraction: UInt8 = 8

    let code: UInt8
    let zone: [UInt8]

    init(code: UInt8, zone: [UInt8]) {
        self.code = code
        self.zone = zone
    }

    init?(validating code: UInt8, zone: [UInt8]) {
        switch code {
        case 0: guard zone.isEmpty else { return nil }
        case 1, 2, 3, 5, 6, 7, 10, 11, 14, 15: guard Calendar8601.isZone(zone[...]) else { return nil }
        default: return nil
        }
        self.init(code: code, zone: zone)
    }

    var hasTime: Bool { code & 3 != 0 }
    var fractionDigits: Int { hasTime ? (Int(code & 3) - 1) * 3 : 0 }
    var omitsZeroFraction: Bool { code & Self.omitsZeroFraction != 0 }
    var separator: UInt8 { code & Self.spaceSeparator != 0 ? 0x20 : 0x54 }

    var unitsPerSecond: Int64 {
        switch code & 3 {
        case 2: return 1000
        case 3: return 1_000_000
        default: return 1
        }
    }

    var unitsPerDay: Int64 { hasTime ? 86400 * unitsPerSecond : 1 }

    var validRange: ClosedRange<Int64> {
        -719_162 * unitsPerDay...2_932_897 * unitsPerDay - 1
    }

    func text(for value: Int64) -> String {
        let (days, rest) = Calendar8601.split(value, by: unitsPerDay)
        let (seconds, fraction) = Calendar8601.split(rest, by: unitsPerSecond)
        return String(unsafeUninitializedCapacity: 40) { buffer in
            var writer = DigitWriter(buffer: buffer)
            writer.date(Calendar8601.civil(fromDays: days))
            guard hasTime else { return writer.count }
            writer.byte(separator)
            writer.time(seconds)
            if fractionDigits > 0, fraction != 0 || !omitsZeroFraction {
                writer.byte(0x2e)
                writer.digits(fraction, fractionDigits)
            }
            for byte in zone {
                writer.byte(byte)
            }
            return writer.count
        }
    }

    func date(for value: Int64) -> Date? {
        guard let offset = Calendar8601.offset(zone[...]) else { return nil }
        let (seconds, fraction) = Calendar8601.split(value, by: unitsPerSecond)
        return Calendar8601.date(seconds: seconds - offset, fraction: Double(fraction) / Double(unitsPerSecond))
    }
}

struct DigitWriter {
    private let buffer: UnsafeMutableBufferPointer<UInt8>
    private(set) var count = 0

    init(buffer: UnsafeMutableBufferPointer<UInt8>) {
        self.buffer = buffer
    }

    mutating func byte(_ value: UInt8) {
        buffer[count] = value
        count += 1
    }

    mutating func digits(_ value: Int64, _ width: Int) {
        var rest = value
        var position = count + width
        while position > count {
            position -= 1
            buffer[position] = 0x30 + UInt8(truncatingIfNeeded: rest % 10)
            rest /= 10
        }
        count += width
    }

    mutating func date(_ day: Calendar8601.Day) {
        digits(day.year, 4)
        byte(0x2d)
        digits(day.month, 2)
        byte(0x2d)
        digits(day.day, 2)
    }

    mutating func time(_ seconds: Int64) {
        digits(seconds / 3600, 2)
        byte(0x3a)
        digits(seconds / 60 % 60, 2)
        byte(0x3a)
        digits(seconds % 60, 2)
    }
}

enum Calendar8601 {
    struct Day {
        let year: Int64
        let month: Int64
        let day: Int64
    }

    private static let referenceOffset: Int64 = 978_307_200
    private static let maxDateLength = 40
    private static let writableSeconds = Double(days(year: 0, month: 1, day: 1) * 86400)..<253_402_300_800

    static func split(_ value: Int64, by unit: Int64) -> (Int64, Int64) {
        let (quotient, remainder) = value.quotientAndRemainder(dividingBy: unit)
        return remainder < 0 ? (quotient - 1, remainder + unit) : (quotient, remainder)
    }

    static func civil(fromDays days: Int64) -> Day {
        let shifted = days + 719_468
        let (era, dayOfEra) = split(shifted, by: 146_097)
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let shiftedMonth = (5 * dayOfYear + 2) / 153
        let month = shiftedMonth < 10 ? shiftedMonth + 3 : shiftedMonth - 9
        return Day(
            year: yearOfEra + era * 400 + (month <= 2 ? 1 : 0),
            month: month,
            day: dayOfYear - (153 * shiftedMonth + 2) / 5 + 1
        )
    }

    static func days(year: Int64, month: Int64, day: Int64) -> Int64 {
        let shiftedYear = month <= 2 ? year - 1 : year
        let (era, yearOfEra) = split(shiftedYear, by: 400)
        let dayOfYear = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    @inline(__always)
    static func number(_ text: UnsafeBufferPointer<UInt8>, _ start: Int, _ width: Int) -> Int64? {
        var value: Int64 = 0
        var i = start
        while i < start + width {
            let digit = text[i] &- 0x30
            guard digit < 10 else { return nil }
            value = value * 10 + Int64(digit)
            i += 1
        }
        return value
    }

    static func days(_ text: UnsafeBufferPointer<UInt8>, minYear: Int64 = 1) -> Int64? {
        guard text.count >= 10, text[4] == 0x2d, text[7] == 0x2d,
              let year = number(text, 0, 4), let month = number(text, 5, 2), let day = number(text, 8, 2),
              year >= minYear, month >= 1, month <= 12, day >= 1, day <= length(ofMonth: month, year: year)
        else { return nil }
        return days(year: year, month: month, day: day)
    }

    static func seconds(_ text: UnsafeBufferPointer<UInt8>) -> Int64? {
        guard text.count >= 19, text[13] == 0x3a, text[16] == 0x3a,
              let hour = number(text, 11, 2), let minute = number(text, 14, 2), let second = number(text, 17, 2),
              hour < 24, minute < 60, second < 60
        else { return nil }
        return hour * 3600 + minute * 60 + second
    }

    private static func length(ofMonth month: Int64, year: Int64) -> Int64 {
        switch month {
        case 2: return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    static func isZone(_ zone: ArraySlice<UInt8>) -> Bool {
        if zone.isEmpty || zone.elementsEqual([0x5a]) { return true }
        guard zone.count == 6, let sign = zone.first, sign == 0x2b || sign == 0x2d else { return false }
        return zone.dropFirst().enumerated().allSatisfy { position, byte in
            position == 2 ? byte == 0x3a : byte >= 0x30 && byte <= 0x39
        }
    }

    static func offset(_ zone: ArraySlice<UInt8>) -> Int64? {
        guard !zone.isEmpty, isZone(zone) else { return nil }
        if zone.count == 1 { return 0 }
        let digits = zone.filter { $0 >= 0x30 && $0 <= 0x39 }.map { Int64($0) - 0x30 }
        guard digits.count == 4 else { return nil }
        let offset = (digits[0] * 10 + digits[1]) * 3600 + (digits[2] * 10 + digits[3]) * 60
        return zone.first == 0x2d ? -offset : offset
    }

    static func date(seconds: Int64, fraction: Double) -> Date {
        Date(timeIntervalSinceReferenceDate: Double(seconds - referenceOffset) + fraction)
    }

    static func date(from text: String) -> Date? {
        let bytes = Array(text.utf8.prefix(maxDateLength + 1))
        guard bytes.count >= 20, bytes.count <= maxDateLength, bytes[10] == 0x54 || bytes[10] == 0x20 else {
            return nil
        }
        return bytes.withUnsafeBufferPointer { buffer -> Date? in
            guard let days = days(buffer, minYear: 0), let seconds = seconds(buffer) else { return nil }
            var position = 19
            var fraction = 0.0
            if buffer[position] == 0x2e {
                position += 1
                let start = position
                var digits = 0.0
                var scale = 1.0
                while position < buffer.count, buffer[position] >= 0x30, buffer[position] <= 0x39 {
                    if position - start < 9 {
                        digits = digits * 10 + Double(buffer[position] - 0x30)
                        scale *= 10
                    }
                    position += 1
                }
                guard position > start else { return nil }
                fraction = digits / scale
            }
            guard let offset = offset(bytes[position...]) else { return nil }
            return date(seconds: days * 86400 + seconds - offset, fraction: fraction)
        }
    }

    static func text(for date: Date) -> String? {
        let interval = date.timeIntervalSinceReferenceDate
        let reference = Double(referenceOffset)
        guard interval + reference >= writableSeconds.lowerBound, interval + reference < writableSeconds.upperBound
        else { return nil }
        let whole = interval.rounded(.down)
        let micros = Int64(((interval - whole) * 1_000_000).rounded())
        let seconds = Int64(whole) + referenceOffset + micros / 1_000_000
        let layout = DateLayout(code: 3 | DateLayout.omitsZeroFraction, zone: [0x5a])
        let total = seconds * 1_000_000 + micros % 1_000_000
        guard total <= layout.validRange.upperBound else { return nil }
        return layout.text(for: total)
    }
}
