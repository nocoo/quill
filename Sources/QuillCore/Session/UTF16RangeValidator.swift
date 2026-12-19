import Foundation

public struct CheckedRange: Sendable, Equatable {
    public let location: Int
    public let length: Int
    public var end: Int { location + length }
    public var isEmpty: Bool { length == 0 }
    public var swiftRange: Range<Int> { location..<end }

    public init(location: Int, length: Int) {
        self.location = location
        self.length = length
    }
}

public enum UTF16RangeValidator {
    public static let cfNotFound = -1

    private static func isTrailSurrogate(_ unit: UInt16) -> Bool {
        unit >= 0xDC00 && unit <= 0xDFFF
    }

    public static func validate(
        location: Int,
        length: Int,
        units: [UInt16],
        requireNonEmpty: Bool
    ) -> CheckedRange? {
        guard location != cfNotFound, length != cfNotFound else { return nil }
        let count = units.count
        guard location >= 0, location <= count else { return nil }
        guard length >= 0, length <= count - location else { return nil }
        if requireNonEmpty && length == 0 {
            return nil
        }
        let end = location + length
        if location < count && isTrailSurrogate(units[location]) {
            return nil
        }
        if end > 0 && end < count && isTrailSurrogate(units[end]) {
            return nil
        }
        return CheckedRange(location: location, length: length)
    }

    public static func validateRangeOnly(location: Int, length: Int) -> CheckedRange? {
        guard location != cfNotFound, length != cfNotFound else { return nil }
        guard location >= 0, length >= 0, location <= Int.max - length else { return nil }
        return CheckedRange(location: location, length: length)
    }

    public static func sliceEquals(units: [UInt16], range: CheckedRange, expected: String) -> Bool {
        let slice = Array(units[range.swiftRange])
        return slice == Array(expected.utf16)
    }
}
