import Foundation

extension Calendar {
    /// Gregorian in UTC, so day and month boundaries in tests never depend on the machine.
    public static let utcGregorian: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()
}

extension Date {
    /// A fixed instant in UTC, for readable test fixtures: `.utc(2025, 1, 31, hour: 12)`.
    public static func utc(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0, minute: Int = 0) -> Date {
        let components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
        guard let date = Calendar.utcGregorian.date(from: components) else {
            preconditionFailure("Invalid fixture date \(components)")
        }
        return date
    }
}
