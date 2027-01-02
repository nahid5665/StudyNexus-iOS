import Foundation

/// Calendar date without time zone, stored as `YYYY-MM-DD` (mirrors `java.time.LocalDate` usage upstream).
public struct LocalDate: Hashable, Comparable, Codable, CustomStringConvertible, Sendable {
    public let year: Int
    public let month: Int
    public let day: Int

    private static let utcCalendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.locale = Locale(identifier: "en_US_POSIX")
        return c
    }()

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    public init?(_ string: String) {
        let parts = string.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              (1...12).contains(m), (1...31).contains(d) else { return nil }
        var comps = DateComponents()
        comps.year = y; comps.month = m; comps.day = d
        guard let date = LocalDate.utcCalendar.date(from: comps) else { return nil }
        let back = LocalDate.utcCalendar.dateComponents([.year, .month, .day], from: date)
        guard back.year == y, back.month == m, back.day == d else { return nil }
        self.init(year: y, month: m, day: d)
    }

    public init(date: Date, timeZone: TimeZone) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day], from: date)
        self.init(year: c.year ?? 1970, month: c.month ?? 1, day: c.day ?? 1)
    }

    public static func today(in timeZone: TimeZone) -> LocalDate {
        LocalDate(date: Date(), timeZone: timeZone)
    }

    /// Midnight UTC of this calendar date (only for arithmetic, never for display in a user zone).
    var utcDate: Date {
        var comps = DateComponents()
        comps.year = year; comps.month = month; comps.day = day
        return LocalDate.utcCalendar.date(from: comps) ?? Date(timeIntervalSince1970: 0)
    }

    /// The instant at which this date starts in `timeZone`.
    public func startOfDay(in timeZone: TimeZone) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        var comps = DateComponents()
        comps.year = year; comps.month = month; comps.day = day
        comps.hour = 0; comps.minute = 0; comps.second = 0
        return cal.date(from: comps) ?? utcDate
    }

    public func plusDays(_ n: Int) -> LocalDate {
        let cal = LocalDate.utcCalendar
        guard let d = cal.date(byAdding: .day, value: n, to: utcDate) else { return self }
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return LocalDate(year: c.year ?? year, month: c.month ?? month, day: c.day ?? day)
    }

    public func plusWeeks(_ n: Int) -> LocalDate { plusDays(7 * n) }

    /// Same semantics as `java.time.LocalDate.plusMonths`: a day that does not exist in the target
    /// month is clamped to that month's last day (31 Jan + 1 month = 28/29 Feb).
    public func plusMonths(_ n: Int) -> LocalDate {
        let cal = LocalDate.utcCalendar
        guard let d = cal.date(byAdding: .month, value: n, to: utcDate) else { return self }
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return LocalDate(year: c.year ?? year, month: c.month ?? month, day: c.day ?? day)
    }

    /// Whole days from `self` to `other` (`other - self`).
    public func days(until other: LocalDate) -> Int {
        LocalDate.utcCalendar.dateComponents([.day], from: utcDate, to: other.utcDate).day ?? 0
    }

    /// 0 = Sunday … 6 = Saturday (the numbering stored in `schedule.day_of_week` and rest weekdays).
    public var weekdaySun0: Int {
        LocalDate.utcCalendar.component(.weekday, from: utcDate) - 1
    }

    /// ISO weekday: 1 = Monday … 7 = Sunday (matches `LocalDate.dayOfWeek.value`).
    public var isoWeekdayMon1: Int { ((weekdaySun0 + 6) % 7) + 1 }

    public var dayOfYear: Int {
        LocalDate.utcCalendar.ordinality(of: .day, in: .year, for: utcDate) ?? 1
    }

    public var daysInMonth: Int {
        LocalDate.utcCalendar.range(of: .day, in: .month, for: utcDate)?.count ?? 30
    }

    /// The Sunday on or before this date.
    public var startOfWeekSunday: LocalDate { plusDays(-weekdaySun0) }

    /// First day of the month.
    public var firstOfMonth: LocalDate { LocalDate(year: year, month: month, day: 1) }

    public var description: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    public static func < (lhs: LocalDate, rhs: LocalDate) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = LocalDate(raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid date \(raw)")
        }
        self = parsed
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

/// Wall-clock date+time without a zone (used by the calendar and floating-time paths of the .ics engine).
public struct LocalDateTime: Hashable, Sendable {
    public var date: LocalDate
    public var hour: Int
    public var minute: Int
    public var second: Int

    public init(date: LocalDate, hour: Int = 0, minute: Int = 0, second: Int = 0) {
        self.date = date; self.hour = hour; self.minute = minute; self.second = second
    }

    /// Resolves to an instant in `timeZone`. A wall time skipped by a DST change moves forward by the gap.
    public func instant(in timeZone: TimeZone) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        var comps = DateComponents()
        comps.year = date.year; comps.month = date.month; comps.day = date.day
        comps.hour = hour; comps.minute = minute; comps.second = second
        if let d = cal.date(from: comps) { return d }
        // Nonexistent local time: step forward in 15 min increments (gap lengths are 30/60 min).
        for step in 1...8 {
            var c2 = comps
            c2.minute = (c2.minute ?? 0) + step * 15
            if let d = cal.date(from: c2) { return d }
        }
        return date.startOfDay(in: timeZone).addingTimeInterval(TimeInterval(hour * 3600 + minute * 60 + second))
    }

    public func timeString() -> String {
        String(format: "%02d:%02d", hour, minute)
    }

    public static func now(in timeZone: TimeZone, date: Date = Date()) -> LocalDateTime {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return LocalDateTime(
            date: LocalDate(year: c.year ?? 1970, month: c.month ?? 1, day: c.day ?? 1),
            hour: c.hour ?? 0, minute: c.minute ?? 0, second: c.second ?? 0
        )
    }

    public func adding(minutes: Int) -> LocalDateTime {
        let d = instant(in: .utc).addingTimeInterval(TimeInterval(minutes * 60))
        return LocalDateTime.now(in: .utc, date: d)
    }

    /// Compares wall-clock times of day (HH:mm:ss).
    public func isTimeBefore(_ other: LocalDateTime) -> Bool {
        (hour, minute, second) < (other.hour, other.minute, other.second)
    }
}

public enum IsoTime {
    private static let writer: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = TimeZone(identifier: "UTC")!
        return f
    }()

    private static let reader: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let readerFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let fallback: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ssXXXXX"
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }()

    public static func now() -> String { string(Date()) }
    public static func string(_ date: Date) -> String { writer.string(from: date) }

    /// Parses ISO-8601 timestamps with `Z` or numeric offsets, with or without fractional seconds.
    public static func parse(_ raw: String?) -> Date? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if let d = reader.date(from: raw) { return d }
        if let d = readerFractional.date(from: raw) { return d }
        if let d = fallback.date(from: raw) { return d }
        // Offset with fractional seconds (e.g. 2027-01-02T12:00:00.123+02:00)
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX"
        if let d = fmt.date(from: raw) { return d }
        // First 19 characters as UTC (TimeFormatter.formatTimestamp semantics)
        if raw.count >= 19 {
            let clipped = String(raw.prefix(19)).replacingOccurrences(of: " ", with: "T") + "Z"
            if let d = reader.date(from: clipped) { return d }
        }
        return nil
    }
}

public extension TimeZone {
    /// Trimmed valid zone or UTC.
    static func validated(_ raw: String) -> TimeZone {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return TimeZone(identifier: trimmed) ?? TimeZone(identifier: "UTC")!
    }

    static var utc: TimeZone { TimeZone(identifier: "UTC")! }
}
