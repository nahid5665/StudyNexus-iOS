import Foundation

/// Streak rules shared with StudyNexus Desktop.
public enum StreakPolicyMode: String, CaseIterable, Codable, Sendable {
    case standard
    case strict
    case flexible

    public var maxFreezes: Int {
        switch self {
        case .standard: return 3
        case .strict: return 0
        case .flexible: return 1
        }
    }

    public var maxBridgeDays: Int {
        switch self {
        case .standard: return 2
        case .strict: return 0
        case .flexible: return 1
        }
    }

    public var maxRestDays: Int {
        switch self {
        case .standard: return 1
        case .strict: return 0
        case .flexible: return 2
        }
    }

    public var strictness: Int {
        switch self {
        case .standard: return 1
        case .strict: return 2
        case .flexible: return 0
        }
    }
}

public struct StreakPolicyRule: Equatable, Sendable {
    public var effectiveFrom: LocalDate
    public var mode: StreakPolicyMode
    public var minDailyMinutes: Int
    /// 0 = Sunday … 6 = Saturday
    public var restWeekdays: Set<Int>

    public init(effectiveFrom: LocalDate, mode: StreakPolicyMode, minDailyMinutes: Int = 15, restWeekdays: Set<Int> = []) {
        self.effectiveFrom = effectiveFrom
        self.mode = mode
        self.minDailyMinutes = minDailyMinutes
        self.restWeekdays = restWeekdays
    }

    public var requiredMinutes: Int { max(minDailyMinutes, StreakEngine.minDailyMinutesFloor) }
    public func isRestDay(_ date: LocalDate) -> Bool { restWeekdays.contains(date.weekdaySun0) }
}

public struct DayActivity: Equatable, Sendable {
    public var date: LocalDate
    public var totalMinutes: Int
    public init(date: LocalDate, totalMinutes: Int) {
        self.date = date
        self.totalMinutes = totalMinutes
    }
}

public struct StreakSummary: Equatable, Sendable {
    public var currentStreak: Int = 0
    public var longestStreak: Int = 0
    public var bankedFreezes: Int = 0
    public var maxFreezes: Int = StreakPolicyMode.standard.maxFreezes
    public var daysUntilNextFreeze: Int = 0
    public var todayQualified: Bool = false
    public var todayMinutes: Int = 0
    public var minDailyMinutes: Int = 15
    public var consistency30dPct: Int = 0

    public init() {}
}

public enum StreakEngine {
    public static let minDailyMinutesFloor = 10
    public static let earnEveryDays = 7
    private static let consistencyDays = 30

    static let defaultRule = StreakPolicyRule(effectiveFrom: LocalDate(year: 1970, month: 1, day: 1), mode: .standard)

    public static func validateTimezone(_ tz: String) -> String {
        let trimmed = tz.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let zone = TimeZone(identifier: trimmed) else { return "UTC" }
        return zone.identifier
    }

    public static func localDateInTz(_ utcTimestamp: String, _ timezone: String) -> LocalDate {
        let zone = TimeZone.validated(timezone)
        let instant = IsoTime.parse(utcTimestamp) ?? Date()
        return LocalDate(date: instant, timeZone: zone)
    }

    /// The rules in force on `date`: the latest ones that had started by then.
    public static func ruleForDate(_ date: LocalDate, _ rules: [StreakPolicyRule]) -> StreakPolicyRule {
        var best: StreakPolicyRule?
        for rule in rules where !(rule.effectiveFrom > date) {
            if best == nil || rule.effectiveFrom >= best!.effectiveFrom { best = rule }
        }
        return best ?? defaultRule
    }

    /// Replays every day since the first one that counted, under the rules in force on that day.
    public static func computeStreak(days: [DayActivity], today: LocalDate, rules: [StreakPolicyRule] = []) -> StreakSummary {
        var minutesByDate: [LocalDate: Int] = [:]
        for d in days { minutesByDate[d.date, default: 0] += d.totalMinutes }
        let sortedRules = rules.sorted { $0.effectiveFrom < $1.effectiveFrom }
        let todayRule = ruleForDate(today, sortedRules)

        func counts(_ date: LocalDate, _ rule: StreakPolicyRule) -> Bool {
            (minutesByDate[date] ?? 0) >= rule.requiredMinutes
        }

        var base = StreakSummary()
        base.maxFreezes = todayRule.mode.maxFreezes
        base.daysUntilNextFreeze = todayRule.mode.maxFreezes > 0 ? earnEveryDays : 0
        base.todayQualified = counts(today, todayRule)
        base.todayMinutes = minutesByDate[today] ?? 0
        base.minDailyMinutes = todayRule.requiredMinutes

        guard let firstDay = minutesByDate.keys
            .filter({ !($0 > today) && counts($0, ruleForDate($0, sortedRules)) })
            .min() else { return base }

        var current = 0, longest = 0, banked = 0, progress = 0, missedInARow = 0
        let consistencyStart = max(today.plusDays(-(consistencyDays - 1)), firstDay)
        var plannedDays = 0, countedDays = 0
        var ruleIndex = -1
        var rule = defaultRule
        var day = firstDay

        while !(day > today) {
            while ruleIndex + 1 < sortedRules.count && !(sortedRules[ruleIndex + 1].effectiveFrom > day) {
                ruleIndex += 1
            }
            if ruleIndex >= 0 && ruleIndex < sortedRules.count { rule = sortedRules[ruleIndex] } else { rule = defaultRule }
            let counted = counts(day, rule)
            let cap = rule.mode.maxFreezes
            banked = min(banked, cap)
            if cap == 0 { progress = 0 }

            if counted {
                current += 1
                longest = max(longest, current)
                missedInARow = 0
                if cap > 0 {
                    progress += 1
                    if progress >= earnEveryDays {
                        progress = 0
                        banked = min(banked + 1, cap)
                    }
                }
            } else if day < today && !rule.isRestDay(day) {
                missedInARow += 1
                if current > 0 && missedInARow <= rule.mode.maxBridgeDays && banked > 0 {
                    banked -= 1
                } else {
                    current = 0
                    progress = 0
                }
            }

            if !(day < consistencyStart) && (counted || !rule.isRestDay(day)) {
                plannedDays += 1
                if counted { countedDays += 1 }
            }
            day = day.plusDays(1)
        }

        base.currentStreak = current
        base.longestStreak = longest
        base.bankedFreezes = banked
        base.daysUntilNextFreeze = banked >= base.maxFreezes ? 0 : earnEveryDays - progress
        base.consistency30dPct = plannedDays == 0 ? 0 : countedDays * 100 / plannedDays
        return base
    }
}
