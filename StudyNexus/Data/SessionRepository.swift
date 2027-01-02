import Foundation
import Observation

struct SessionRow: Identifiable, Equatable {
    var id: String
    var title: String
    var mode: String
    var durationMinutes: Int
    var interruptions: Int
    var localDate: String
    var roadmapId: String? = nil
    var topicId: String? = nil
    var notes: String? = nil
    var createdAt: String
}

@Observable
final class SessionRepository {
    private let database: StudyNexusDatabase
    private(set) var sessionVersion: Int = 0

    init(database: StudyNexusDatabase) {
        self.database = database
    }

    func notifyChanged() { sessionVersion += 1 }

    @discardableResult
    func logSession(
        title: String,
        mode: String,
        durationMinutes: Int,
        interruptions: Int,
        timezone: String,
        roadmapId: String? = nil,
        topicId: String? = nil,
        notes: String? = nil
    ) -> String {
        let id = UUID().uuidString
        let now = IsoTime.now()
        let localDate = StreakEngine.localDateInTz(now, timezone).description
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try database.db.write { db in
                try db.run(
                    """
                    INSERT INTO session (id, roadmap_id, topic_id, title, mode, duration_minutes, interruptions, notes, local_date, created_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    [
                        .text(id), .text(roadmapId), .text(topicId),
                        .text(trimmedTitle.isEmpty ? "Focus Session" : trimmedTitle),
                        .text(mode), .int(max(1, durationMinutes)), .int(max(0, interruptions)),
                        .text(notes), .text(localDate), .text(now), .text(now),
                    ]
                )
            }
        } catch {
            AppLogger.shared.error("Session", "Logging session failed: \(error.localizedDescription)")
        }
        notifyChanged()
        return id
    }

    func listRecentSessions(limit: Int = 200, roadmapId: String? = nil, startDate: String? = nil, endDate: String? = nil) -> [SessionRow] {
        var whereParts: [String] = []
        var args: [SQLArg] = []
        if let rm = roadmapId, !rm.isEmpty { whereParts.append("roadmap_id = ?"); args.append(.text(rm)) }
        if let s = startDate, !s.isEmpty { whereParts.append("local_date >= ?"); args.append(.text(s)) }
        if let e = endDate, !e.isEmpty { whereParts.append("local_date <= ?"); args.append(.text(e)) }
        let whereClause = whereParts.isEmpty ? "" : "WHERE " + whereParts.joined(separator: " AND ")
        args.append(.int(limit))
        let sql = """
            SELECT id, title, mode, duration_minutes, interruptions, local_date, roadmap_id, topic_id, notes, created_at
            FROM session
            \(whereClause)
            ORDER BY created_at DESC
            LIMIT ?
            """
        return (try? database.db.read { db in
            try db.query(sql, args).map { c in
                SessionRow(
                    id: c.string("id") ?? "",
                    title: c.string("title") ?? "",
                    mode: c.string("mode") ?? "focus",
                    durationMinutes: c.int("duration_minutes"),
                    interruptions: c.int("interruptions"),
                    localDate: c.string("local_date") ?? "",
                    roadmapId: c.string("roadmap_id"),
                    topicId: c.string("topic_id"),
                    notes: c.string("notes"),
                    createdAt: c.string("created_at") ?? ""
                )
            }
        }) ?? []
    }

    func updateSession(
        id: String,
        title: String,
        durationMinutes: Int,
        mode: String,
        notes: String?,
        timezone: String,
        newLocalDate: String? = nil,
        roadmapId: String? = nil,
        topicId: String? = nil
    ) {
        do {
            try database.db.write { db in
                let existing = try db.query("SELECT created_at FROM session WHERE id = ?", [.text(id)]).first?.string("created_at")
                var updatedCreatedAt = existing ?? IsoTime.now()
                if let newDate = newLocalDate, let parsedDate = LocalDate(newDate) {
                    let zone = TimeZone.validated(timezone)
                    let existingTime: (Int, Int, Int)
                    if let created = existing, let instant = IsoTime.parse(created) {
                        var cal = Calendar(identifier: .gregorian)
                        cal.timeZone = zone
                        let c = cal.dateComponents([.hour, .minute, .second], from: instant)
                        existingTime = (c.hour ?? 12, c.minute ?? 0, c.second ?? 0)
                    } else {
                        existingTime = (12, 0, 0)
                    }
                    let instant = LocalDateTime(date: parsedDate, hour: existingTime.0, minute: existingTime.1, second: existingTime.2).instant(in: zone)
                    updatedCreatedAt = IsoTime.string(instant)
                }
                let recomputedLocalDate = StreakEngine.localDateInTz(updatedCreatedAt, timezone).description
                let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                try db.run(
                    """
                    UPDATE session SET title = ?, duration_minutes = ?, mode = ?, notes = ?, roadmap_id = ?, topic_id = ?,
                        created_at = ?, local_date = ?, updated_at = ? WHERE id = ?
                    """,
                    [
                        .text(trimmedTitle.isEmpty ? "Focus Session" : trimmedTitle),
                        .int(max(1, durationMinutes)), .text(mode), .text(notes?.nilIfBlank),
                        .text(roadmapId), .text(topicId), .text(updatedCreatedAt), .text(recomputedLocalDate),
                        .text(IsoTime.now()), .text(id),
                    ]
                )
            }
        } catch {
            AppLogger.shared.error("Session", "Updating session failed: \(error.localizedDescription)")
        }
        notifyChanged()
    }

    func deleteSession(_ id: String) {
        _ = try? database.db.write { db in try db.run("DELETE FROM session WHERE id = ?", [.text(id)]) }
        notifyChanged()
    }

    func bulkDeleteSessions(_ ids: [String]) {
        if ids.isEmpty { return }
        _ = try? database.db.write { db in
            for id in ids { try db.run("DELETE FROM session WHERE id = ?", [.text(id)]) }
        }
        notifyChanged()
    }

    func streakSummary(today: LocalDate, rules: [StreakPolicyRule]) -> StreakSummary {
        StreakEngine.computeStreak(days: dailyMinutesTotals().map { DayActivity(date: $0.key, totalMinutes: $0.value) }, today: today, rules: rules)
    }

    func dailyMinutesTotals() -> [LocalDate: Int] {
        var out: [LocalDate: Int] = [:]
        _ = try? database.db.read { db in
            let rows = try db.query("SELECT local_date, COALESCE(SUM(duration_minutes), 0) AS total FROM session GROUP BY local_date")
            for c in rows {
                guard let d = LocalDate(c.string("local_date") ?? "") else { continue }
                out[d] = c.int("total")
            }
        }
        return out
    }
}
