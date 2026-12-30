import Foundation

public enum StatsEngine {
    public static func formatDuration(_ minutes: Int) -> String {
        let m = max(0, minutes)
        let hrs = m / 60
        let mins = m % 60
        return hrs == 0 ? "\(mins)m" : "\(hrs)h \(mins)m"
    }

    /// Legacy helper kept for parity with the golden stats fixture.
    public static func displayStreakForGap(
        lastSessionDate: LocalDate?,
        storedStreak: Int,
        today: LocalDate,
        remainingFreezes: Int,
        autoConsumeFreeze: Bool
    ) -> Int {
        guard let last = lastSessionDate else { return 0 }
        let diffDays = last.days(until: today)
        if diffDays <= 1 { return storedStreak }
        if diffDays <= 4 && autoConsumeFreeze {
            let freezesNeeded = diffDays - 1
            if remainingFreezes >= freezesNeeded { return storedStreak }
        }
        return 0
    }
}

/// How a roadmap is doing against its target length.
public enum StudyPace: String, Sendable {
    case completed = "Completed"
    case planned = "Planned"
    case paused = "Paused"
    case behind = "Behind pace"
    case onPace = "On pace"

    public var label: String { rawValue }

    /// A roadmap is behind once its finished topics trail the days used by more than a tenth.
    public static func of(status: String, started: LocalDate, targetDays: Int, doneTopics: Int, totalTopics: Int, today: LocalDate) -> StudyPace {
        if status == "completed" || (totalTopics > 0 && doneTopics >= totalTopics) { return .completed }
        if status == "planned" { return .planned }
        if status == "paused" { return .paused }
        let daysUsed = max(0, started.days(until: today)) + 1
        let expected = min(1.0, Double(daysUsed) / Double(max(1, targetDays)))
        let isBehind = totalTopics > 0 && Double(doneTopics) / Double(totalTopics) + 0.1 < expected
        return isBehind ? .behind : .onPace
    }
}

/// Colour strength of a day in the activity chart, 0...4. The strongest means the goal was reached.
public func heatLevel(minutes: Int, dailyGoalMinutes: Int) -> Int {
    if minutes <= 0 { return 0 }
    let ratio = Double(minutes) / Double(max(1, dailyGoalMinutes))
    if ratio >= 1 { return 4 }
    if ratio >= 0.65 { return 3 }
    if ratio >= 0.35 { return 2 }
    return 1
}

/// The Sunday that starts the week of `day`.
public func startOfWeek(_ day: LocalDate) -> LocalDate { day.startOfWeekSunday }

public func formatHours(_ minutes: Int) -> String {
    String(format: "%.1fh", Double(minutes) / 60.0)
}
