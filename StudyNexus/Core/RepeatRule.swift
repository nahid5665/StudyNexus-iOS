import Foundation

/// A start date that may repeat every few days or months (mirrors `repeat.rs` on desktop).
///
/// Every date is counted from `start`, never from the date before it, so a monthly routine on the
/// 31st falls on 28/29 February and is back on the 31st in March.
public struct RepeatRule: Equatable, Sendable {
    public let start: LocalDate
    public let unit: String?
    public let every: Int
    public let until: LocalDate?

    private init(start: LocalDate, unit: String?, every: Int, until: LocalDate?) {
        self.start = start; self.unit = unit; self.every = every; self.until = until
    }

    public static let maxEvery = 1000

    public static func once(_ start: LocalDate) -> RepeatRule {
        RepeatRule(start: start, unit: nil, every: 1, until: nil)
    }

    /// Nil for an unknown unit, a number out of range, or an end date before the start.
    public static func every(start: LocalDate, unit: String, every: Int, until: LocalDate?) -> RepeatRule? {
        if unit != "day" && unit != "month" { return nil }
        if every < 1 || every > maxEvery { return nil }
        if let until = until, until < start { return nil }
        return RepeatRule(start: start, unit: unit, every: every, until: until)
    }

    /// From stored text. Nil too if `until` is present but not a date.
    public static func parse(start: LocalDate, unit: String?, every: Int?, until: String?) -> RepeatRule? {
        guard let unit = unit, let every = every else { return nil }
        var end: LocalDate?
        if let until = until {
            guard let parsed = LocalDate(until) else { return nil }
            end = parsed
        }
        return RepeatRule.every(start: start, unit: unit, every: every, until: end)
    }

    public func occursOn(_ day: LocalDate) -> Bool {
        lastOnOrBefore(day) == day
    }

    /// The latest date that is not after `day`.
    public func lastOnOrBefore(_ day: LocalDate) -> LocalDate? {
        var limit = day
        if let until = until, until < day { limit = until }
        guard let n = indexAt(limit) else { return nil }
        return nth(n)
    }

    /// The earliest date that is not before `day`.
    public func firstOnOrAfter(_ day: LocalDate) -> LocalDate? {
        let n = indexAt(day)
        let date: LocalDate?
        if n == nil {
            date = start
        } else if nth(n!) == day {
            date = day
        } else if unit == nil {
            return nil
        } else {
            date = nth(n! + 1)
        }
        guard let candidate = date else { return nil }
        if let until = until, candidate > until { return nil }
        return candidate
    }

    /// The next `count` dates from `day` on, leaving out `skipped` ones.
    public func upcoming(_ day: LocalDate, count: Int, skipped: Set<LocalDate> = []) -> [LocalDate] {
        guard count > 0 else { return [] }
        var out: [LocalDate] = []
        var cursor = firstOnOrAfter(day)
        var guardCount = 0
        while let d = cursor, out.count < count, guardCount < 100_000 {
            guardCount += 1
            if !skipped.contains(d) { out.append(d) }
            cursor = firstOnOrAfter(d.plusDays(1))
        }
        return out
    }

    /// The `n`th date after the start. Months without the day use their last day.
    private func nth(_ n: Int) -> LocalDate {
        switch unit {
        case "day": return start.plusDays(n * every)
        case "month": return start.plusMonths(n * every)
        default: return start
        }
    }

    private func indexAt(_ day: LocalDate) -> Int? {
        if day < start { return nil }
        switch unit {
        case "day":
            return start.days(until: day) / every
        case "month":
            let months = (day.year - start.year) * 12 + (day.month - start.month)
            let n = months >= 0 ? months / every : 0
            return nth(n) > day ? n - 1 : n
        default:
            return 0
        }
    }
}

/// How a dated routine repeats, as saved: every `every` days or months, up to and including `until`.
public struct ScheduleRepeat: Equatable, Sendable {
    public var unit: String
    public var every: Int
    public var until: LocalDate?

    public init(unit: String, every: Int, until: LocalDate? = nil) {
        self.unit = unit; self.every = every; self.until = until
    }

    public func rule(_ start: LocalDate) -> RepeatRule? {
        RepeatRule.every(start: start, unit: unit, every: every, until: until)
    }

    /// For example "every 2 weeks until 5 May".
    public func describe(_ today: LocalDate) -> String {
        let isWeeks = unit == "day" && every % 7 == 0
        let count = isWeeks ? every / 7 : every
        let noun = isWeeks ? "week" : unit
        let interval = count == 1 ? "every \(noun)" : "every \(count) \(noun)s"
        guard let until = until else { return interval }
        return "\(interval) until \(formatDay(until, today))"
    }
}

private let DAY_MONTH_FORMATTER: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US")
    f.dateFormat = "d MMM"
    f.timeZone = TimeZone(identifier: "UTC")
    return f
}()

private let DAY_MONTH_YEAR_FORMATTER: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US")
    f.dateFormat = "d MMM yyyy"
    f.timeZone = TimeZone(identifier: "UTC")
    return f
}()

/// "8 Jan", with the year unless it is the current one.
public func formatDay(_ date: LocalDate, _ today: LocalDate) -> String {
    let formatter = date.year == today.year ? DAY_MONTH_FORMATTER : DAY_MONTH_YEAR_FORMATTER
    return formatter.string(from: date.utcDate)
}

/// Formats "HH:mm" as 12h ("h:mm a") or 24h; "24:00" is kept.
public func formatClockTime(_ hhmm: String, _ timeFormat: String) -> String {
    let trimmed = hhmm.trimmingCharacters(in: .whitespaces)
    if trimmed == "24:00" { return timeFormat == "24h" ? "24:00" : "12:00 AM" }
    guard let (h, m) = parseHHMM(trimmed) else { return hhmm }
    if timeFormat == "24h" { return String(format: "%02d:%02d", h, m) }
    let suffix = h >= 12 ? "PM" : "AM"
    let h12 = h % 12 == 0 ? 12 : h % 12
    return String(format: "%d:%02d %@", h12, m, suffix)
}

/// Strict `HH:mm` parser (LocalTime.parse semantics: two-digit hour also accepted by java as 9:00? Java's
/// ISO_LOCAL_TIME accepts "9:00" and "09:00"; we accept both, 0..23, 0..59).
public func parseHHMM(_ raw: String) -> (Int, Int)? {
    let parts = raw.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 2, parts[0].count >= 1, parts[0].count <= 2, parts[1].count == 2,
          let h = Int(parts[0]), let m = Int(parts[1]), (0...23).contains(h), (0...59).contains(m) else { return nil }
    return (h, m)
}
