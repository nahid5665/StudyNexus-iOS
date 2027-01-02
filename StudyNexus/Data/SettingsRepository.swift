import Foundation
import Observation

struct StreakPolicyEntry: Identifiable, Equatable {
    var id: String
    var effectiveFrom: String
    var streakMode: StreakPolicyMode
    var minDailyMinutes: Int
    var restWeekdays: Set<Int>
    var createdAt: String

    func toRule() -> StreakPolicyRule? {
        guard let date = LocalDate(effectiveFrom) else { return nil }
        return StreakPolicyRule(effectiveFrom: date, mode: streakMode, minDailyMinutes: minDailyMinutes, restWeekdays: restWeekdays)
    }
}

struct AppSettings: Equatable {
    var id: String = ""
    var name: String?
    var nickname: String?
    var timezone: String = "UTC"
    var timeFormat: String = "12h"
    var defaultTimerStyle: String = "focus"
    var focusDurationMins: Int = 25
    var breakDurationMins: Int = 5
    var strictFocus: Bool = false
    var timerIncrementMins: Int = 10
    var autoConsumeFreeze: Bool = true
    var autoStartPomodoro: Bool = false
    var showQuote: Bool = true
    var customQuoteText: String?
    var customQuoteAuthor: String?
    var dashboardMetric: String = "topics"
    var dailyGoalMinutes: Int = 60
    var yearlyGoalHours: Int = 500
    var completedTaskRetention: String = "next_day"
    var streakMode: StreakPolicyMode = .standard
    var minDailyMinutes: Int = 15
    var restWeekdays: Set<Int> = []

    var zone: TimeZone { TimeZone.validated(timezone) }
}

@Observable
final class SettingsRepository {
    private let database: StudyNexusDatabase
    private(set) var settings: AppSettings

    init(database: StudyNexusDatabase) {
        self.database = database
        self.settings = AppSettings()
        self.settings = loadFromDb()
    }

    func reload() {
        settings = loadFromDb()
    }

    private func today() -> LocalDate {
        LocalDate.today(in: settings.zone)
    }

    func updateSettings(_ transform: (AppSettings) -> AppSettings) {
        let current = settings
        let next = transform(current)
        do {
            try database.db.write { db in
                try db.run(
                    """
                    UPDATE settings SET name = ?, nickname = ?, timezone = ?, time_format = ?, default_timer_style = ?,
                        focus_duration_mins = ?, break_duration_mins = ?, strict_focus = ?, timer_increment_mins = ?,
                        auto_consume_freeze = ?, auto_start_pomodoro = ?, show_quote = ?, custom_quote_text = ?,
                        custom_quote_author = ?, dashboard_metric = ?, daily_goal_minutes = ?, yearly_goal_hours = ?,
                        completed_task_retention = ?, updated_at = ?
                    WHERE singleton_guard = 1
                    """,
                    [
                        .text(next.name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank),
                        .text(next.nickname?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank),
                        .text(next.timezone),
                        .text(next.timeFormat),
                        .text(next.defaultTimerStyle),
                        .int(max(1, next.focusDurationMins)),
                        .int(max(1, next.breakDurationMins)),
                        .bool(next.strictFocus),
                        .int(max(1, next.timerIncrementMins)),
                        .bool(next.autoConsumeFreeze),
                        .bool(next.autoStartPomodoro),
                        .bool(next.showQuote),
                        .text(next.customQuoteText?.nilIfBlank),
                        .text(next.customQuoteAuthor?.nilIfBlank),
                        .text(next.dashboardMetric == "milestones" ? "milestones" : "topics"),
                        .int(max(0, next.dailyGoalMinutes)),
                        .int(max(0, next.yearlyGoalHours)),
                        .text(next.completedTaskRetention),
                        .text(IsoTime.now()),
                    ]
                )
            }
            settings = next
        } catch {
            AppLogger.shared.error("Settings", "Saving settings failed: \(error.localizedDescription)")
        }
    }

    // MARK: Streak policy history

    func listStreakPolicyHistory() -> [StreakPolicyEntry] {
        (try? database.db.read { db in
            try db.query("SELECT id, effective_from, streak_mode, min_daily_minutes, rest_weekdays_json, created_at FROM streak_policy_history ORDER BY effective_from DESC").map { c in
                let modeRaw = c.string("streak_mode") ?? "standard"
                let mode: StreakPolicyMode = modeRaw == "strict" ? .strict : (modeRaw == "flexible" ? .flexible : .standard)
                let rest = parseRestWeekdays(c.string("rest_weekdays_json") ?? "[]")
                return StreakPolicyEntry(
                    id: c.string("id") ?? "",
                    effectiveFrom: c.string("effective_from") ?? "1970-01-01",
                    streakMode: mode,
                    minDailyMinutes: c.int("min_daily_minutes"),
                    restWeekdays: rest,
                    createdAt: c.string("created_at") ?? ""
                )
            }
        }) ?? []
    }

    func listStreakPolicyRules() -> [StreakPolicyRule] {
        listStreakPolicyHistory().compactMap { $0.toRule() }
    }

    /// Saves new streak rules. Stricter ones apply from today and cancel waiting looser ones;
    /// looser ones apply from tomorrow so they cannot save a day already missed.
    func updateStreakPolicy(mode: StreakPolicyMode, minDailyMinutes: Int, restWeekdays: Set<Int>) {
        let todayDate = today()
        let current = StreakEngine.ruleForDate(todayDate, listStreakPolicyRules())
        let clampedMins = max(minDailyMinutes, StreakEngine.minDailyMinutesFloor)
        let restDays = Array(restWeekdays.filter { (0...6).contains($0) }.sorted().prefix(mode.maxRestDays))
        let restJson = "[" + restDays.map(String.init).joined(separator: ",") + "]"

        let loosening = mode.strictness < current.mode.strictness
            || clampedMins < current.requiredMinutes
            || restDays.contains { !current.restWeekdays.contains($0) }
        let effectiveFrom = loosening ? todayDate.plusDays(1) : todayDate

        do {
            try database.db.write { db in
                if !loosening {
                    try db.run("DELETE FROM streak_policy_history WHERE effective_from > ?", [.text(todayDate.description)])
                }
                let existing = try db.query("SELECT id FROM streak_policy_history WHERE effective_from = ?", [.text(effectiveFrom.description)])
                if existing.isEmpty {
                    try db.run(
                        "INSERT INTO streak_policy_history (streak_mode, min_daily_minutes, rest_weekdays_json, id, effective_from, created_at) VALUES (?, ?, ?, ?, ?, ?)",
                        [.text(mode.rawValue), .int(clampedMins), .text(restJson), .text(UUID().uuidString), .text(effectiveFrom.description), .text(IsoTime.now())]
                    )
                } else {
                    try db.run(
                        "UPDATE streak_policy_history SET streak_mode = ?, min_daily_minutes = ?, rest_weekdays_json = ? WHERE effective_from = ?",
                        [.text(mode.rawValue), .int(clampedMins), .text(restJson), .text(effectiveFrom.description)]
                    )
                }
            }
        } catch {
            AppLogger.shared.error("Settings", "Saving streak rules failed: \(error.localizedDescription)")
        }
        let active = StreakEngine.ruleForDate(todayDate, listStreakPolicyRules())
        settings.streakMode = active.mode
        settings.minDailyMinutes = active.minDailyMinutes
        settings.restWeekdays = active.restWeekdays
    }

    private func loadFromDb() -> AppSettings {
        do {
            return try database.db.read { db in
                var base = AppSettings()
                let rows = try db.query("SELECT * FROM settings WHERE singleton_guard = 1 LIMIT 1")
                if let c = rows.first {
                    base.id = c.string("id") ?? ""
                    base.name = c.string("name")
                    base.nickname = c.string("nickname")
                    base.timezone = c.string("timezone") ?? "UTC"
                    base.timeFormat = c.string("time_format") ?? "12h"
                    base.defaultTimerStyle = c.string("default_timer_style") ?? "focus"
                    base.focusDurationMins = c.int("focus_duration_mins")
                    base.breakDurationMins = c.int("break_duration_mins")
                    base.strictFocus = c.bool("strict_focus")
                    base.timerIncrementMins = c.int("timer_increment_mins")
                    base.autoConsumeFreeze = c.bool("auto_consume_freeze")
                    base.autoStartPomodoro = c.bool("auto_start_pomodoro")
                    base.showQuote = c.bool("show_quote")
                    base.customQuoteText = c.string("custom_quote_text")
                    base.customQuoteAuthor = c.string("custom_quote_author")
                    base.dashboardMetric = c.string("dashboard_metric") ?? "topics"
                    base.dailyGoalMinutes = c.int("daily_goal_minutes")
                    base.yearlyGoalHours = c.int("yearly_goal_hours")
                    base.completedTaskRetention = c.string("completed_task_retention") ?? "next_day"
                }
                let zone = TimeZone.validated(base.timezone)
                let todayStr = LocalDate.today(in: zone).description
                let policy = try db.query(
                    "SELECT streak_mode, min_daily_minutes, rest_weekdays_json FROM streak_policy_history WHERE effective_from <= ? ORDER BY effective_from DESC LIMIT 1",
                    [.text(todayStr)]
                )
                if let p = policy.first {
                    let modeRaw = p.string("streak_mode") ?? "standard"
                    base.streakMode = modeRaw == "strict" ? .strict : (modeRaw == "flexible" ? .flexible : .standard)
                    base.minDailyMinutes = p.int("min_daily_minutes")
                    base.restWeekdays = parseRestWeekdays(p.string("rest_weekdays_json") ?? "[]")
                } else {
                    base.streakMode = .standard
                    base.minDailyMinutes = 15
                    base.restWeekdays = []
                }
                return base
            }
        } catch {
            return AppSettings()
        }
    }
}

func parseRestWeekdays(_ raw: String) -> Set<Int> {
    let trimmed = raw.replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]", with: "")
    return Set(trimmed.components(separatedBy: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) })
}

extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
