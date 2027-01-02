import Foundation

// MARK: - URL validation

/// Returns the trimmed URL when it is an absolute http(s) URL with a host, else nil.
public func normalizeSafeHttpUrl(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return nil }
    guard let comps = URLComponents(string: trimmed), let scheme = comps.scheme?.lowercased() else { return nil }
    guard scheme == "http" || scheme == "https" else { return nil }
    guard let host = comps.host?.trimmingCharacters(in: .whitespaces), !host.isEmpty else { return nil }
    return trimmed
}

// MARK: - CSV

/// Wraps a CSV field and neutralises spreadsheet formula prefixes (`= + - @ TAB CR`).
public func csvEscape(_ value: String) -> String {
    var neutralized = value
    if let first = value.first, first == "=" || first == "+" || first == "-" || first == "@" || first == "\t" || first == "\r" {
        neutralized = "'" + value
    }
    return "\"" + neutralized.replacingOccurrences(of: "\"", with: "\"\"") + "\""
}

// MARK: - Error log sanitising

public enum LogSanitizer {
    private static let urlRegex = try! NSRegularExpression(pattern: "(https?|webcal)://\\S+", options: [.caseInsensitive])
    private static let secretRegex = try! NSRegularExpression(pattern: "((?:token|code|secret|key|auth|password)=)[^&\\s]+", options: [.caseInsensitive])
    private static let unixRegex = try! NSRegularExpression(pattern: "(/(?:data/user|storage|Users|home)/\\S+)")
    private static let winRegex = try! NSRegularExpression(pattern: "([A-Za-z]:\\\\\\S+)")

    public static func sanitize(_ message: String) -> String {
        var text = message
        text = urlRegex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "<redacted-url>")
        text = secretRegex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$1<redacted>")
        text = unixRegex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "<redacted-path>")
        text = winRegex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "<redacted-path>")
        return text
    }
}

// MARK: - LaTeX sanitising (offline KaTeX sandbox)

public enum LatexSanitizer {
    private static let unsafeMacro = try! NSRegularExpression(pattern: "\\\\(?:def|gdef|edef|xdef|catcode)\\b", options: [.caseInsensitive])
    private static let unsafeJsHref = try! NSRegularExpression(pattern: "\\\\href\\s*\\{\\s*javascript:", options: [.caseInsensitive])

    public static func sanitize(_ raw: String) -> String {
        let ns = raw as NSString
        let full = NSRange(location: 0, length: ns.length)
        if unsafeJsHref.firstMatch(in: raw, range: full) != nil { return "\\text{[blocked unsafe link]}" }
        if unsafeMacro.firstMatch(in: raw, range: full) != nil { return "\\text{[macro definitions disabled]}" }
        return String(raw.prefix(4096))
    }
}

// MARK: - Reminder planning

public struct ReminderRoutine: Equatable, Sendable {
    public var id: String
    public var title: String
    public var kind: String
    public var startTime: String
    public var completedToday: Bool
    public init(id: String, title: String, kind: String, startTime: String, completedToday: Bool) {
        self.id = id; self.title = title; self.kind = kind; self.startTime = startTime; self.completedToday = completedToday
    }
}

public struct ReminderIcs: Equatable, Sendable {
    public var uid: String
    public var title: String
    public var startTime: String
    public var isAllDay: Bool
    public var isContinuation: Bool
    public init(uid: String, title: String, startTime: String, isAllDay: Bool, isContinuation: Bool) {
        self.uid = uid; self.title = title; self.startTime = startTime; self.isAllDay = isAllDay; self.isContinuation = isContinuation
    }
}

public struct ReminderTask: Equatable, Sendable {
    public var id: String
    public var title: String
    public var date: String
    public var time: String?
    public var completedAt: String?
    public init(id: String, title: String, date: String, time: String?, completedAt: String?) {
        self.id = id; self.title = title; self.date = date; self.time = time; self.completedAt = completedAt
    }
}

public struct PlannedReminder: Equatable, Sendable {
    public var dedupKey: String
    public var title: String
    public var body: String
    public var triggerAtMs: Int64
    public var requestCode: Int32

    public init(dedupKey: String, title: String, body: String, triggerAtMs: Int64, requestCode: Int32) {
        self.dedupKey = dedupKey; self.title = title; self.body = body; self.triggerAtMs = triggerAtMs; self.requestCode = requestCode
    }
}

public enum ReminderPlanner {
    /// Java/Kotlin `String.hashCode()` — deterministic across launches (used for notification ids).
    public static func javaHash(_ string: String) -> Int32 {
        var h: Int32 = 0
        for unit in string.utf16 {
            h = 31 &* h &+ Int32(unit)
        }
        return h
    }

    public static func buildDueReminderPlan(
        today: LocalDate,
        zone: TimeZone,
        nowMs: Int64,
        classPreMinutes: Int,
        taskRemindersEnabled: Bool,
        schedules: [ReminderRoutine],
        icsOccurrences: [ReminderIcs],
        tasks: [ReminderTask],
        firedKeys: Set<String>,
        timeFormat: String = "24h"
    ) -> [PlannedReminder] {
        var out: [PlannedReminder] = []
        let todayStr = today.description

        func triggerInstant(_ day: LocalDate, hour: Int, minute: Int, minusMinutes: Int) -> Date {
            LocalDateTime(date: day, hour: hour, minute: minute).instant(in: zone).addingTimeInterval(TimeInterval(-minusMinutes * 60))
        }
        func localTimeLabel(_ date: Date) -> String {
            let label = TimeText.hhmm(date, in: zone)
            // LocalTime.toString() drops ":00" seconds; triggers always have zero seconds, so "HH:mm".
            return label
        }

        if classPreMinutes > 0 {
            for item in schedules where !item.completedToday && (item.kind == "class" || item.kind == "event") {
                guard let (h, m) = parseStrictHHMM(item.startTime) else { continue }
                let trigger = triggerInstant(today, hour: h, minute: m, minusMinutes: classPreMinutes)
                let triggerMs = Int64((trigger.timeIntervalSince1970 * 1000).rounded())
                let key = "\(todayStr)|\(item.id)|\(item.kind)|\(localTimeLabel(trigger))"
                if triggerMs > nowMs && !firedKeys.contains(key) {
                    out.append(PlannedReminder(
                        dedupKey: key,
                        title: "Upcoming \(item.kind): \(item.title)",
                        body: "Starts in \(classPreMinutes)m (\(TimeText.formatTime(item.startTime, timeFormat)))",
                        triggerAtMs: triggerMs,
                        requestCode: javaHash(key)
                    ))
                }
            }
            for occ in icsOccurrences where !occ.isAllDay && !occ.isContinuation {
                guard let (h, m) = parseStrictHHMM(occ.startTime) else { continue }
                let trigger = triggerInstant(today, hour: h, minute: m, minusMinutes: classPreMinutes)
                let triggerMs = Int64((trigger.timeIntervalSince1970 * 1000).rounded())
                let key = "\(todayStr)|ics:\(occ.uid):\(occ.startTime)|ics|\(localTimeLabel(trigger))"
                if triggerMs > nowMs && !firedKeys.contains(key) {
                    out.append(PlannedReminder(
                        dedupKey: key,
                        title: "Upcoming class: \(occ.title)",
                        body: "Starts in \(classPreMinutes)m (\(TimeText.formatTime(occ.startTime, timeFormat)))",
                        triggerAtMs: triggerMs,
                        requestCode: javaHash(key)
                    ))
                }
            }
        }

        if taskRemindersEnabled {
            for item in schedules where !item.completedToday && item.kind != "class" && item.kind != "event" {
                guard let (h, m) = parseStrictHHMM(item.startTime) else { continue }
                let trigger = triggerInstant(today, hour: h, minute: m, minusMinutes: 0)
                let triggerMs = Int64((trigger.timeIntervalSince1970 * 1000).rounded())
                let key = "\(todayStr)|\(item.id)|\(item.kind)|\(item.startTime)"
                if triggerMs > nowMs && !firedKeys.contains(key) {
                    out.append(PlannedReminder(
                        dedupKey: key,
                        title: item.title,
                        body: "Starts now (\(TimeText.formatTime(item.startTime, timeFormat)))",
                        triggerAtMs: triggerMs,
                        requestCode: javaHash(key)
                    ))
                }
            }
            for task in tasks {
                guard task.completedAt == nil, task.date == todayStr, let tm = task.time, !tm.isEmpty, let (h, m) = parseStrictHHMM(tm) else { continue }
                let trigger = triggerInstant(today, hour: h, minute: m, minusMinutes: 0)
                let triggerMs = Int64((trigger.timeIntervalSince1970 * 1000).rounded())
                let key = "\(todayStr)|\(task.id)|task|\(tm)"
                if triggerMs > nowMs && !firedKeys.contains(key) {
                    out.append(PlannedReminder(
                        dedupKey: key,
                        title: "Task reminder: \(task.title)",
                        body: "Scheduled for \(TimeText.formatTime(tm, timeFormat))",
                        triggerAtMs: triggerMs,
                        requestCode: javaHash(key)
                    ))
                }
            }
        }

        var seen = Set<String>()
        let unique = out.filter { seen.insert($0.dedupKey).inserted }
        return unique.enumerated().sorted { a, b in
            if a.element.triggerAtMs != b.element.triggerAtMs { return a.element.triggerAtMs < b.element.triggerAtMs }
            return a.offset < b.offset
        }.map { $0.element }
    }
}

// MARK: - Version comparison

public enum VersionCompare {
    private static let versionRegex = try! NSRegularExpression(pattern: "^v?\\d+(\\.\\d+)*(-[0-9A-Za-z.-]+)?$")

    public static func isValidTag(_ tag: String) -> Bool {
        let ns = tag as NSString
        return versionRegex.firstMatch(in: tag, range: NSRange(location: 0, length: ns.length)) != nil
    }

    private static func numbers(_ version: String) -> [Int] {
        var v = version
        if v.hasPrefix("v") { v.removeFirst() }
        if let dash = v.firstIndex(of: "-") { v = String(v[..<dash]) }
        return v.components(separatedBy: ".").map { Int($0) ?? 0 }
    }

    /// Semantic versioning order: 0.1.0-beta.2 < 0.1.0-beta.10 < 0.1.0-rc.1 < 0.1.0.
    public static func compare(_ a: String, _ b: String) -> Int {
        let na = numbers(a), nb = numbers(b)
        for i in 0..<max(na.count, nb.count) {
            let x = i < na.count ? na[i] : 0
            let y = i < nb.count ? nb[i] : 0
            if x != y { return x < y ? -1 : 1 }
        }
        let pa = a.contains("-") ? String(a[a.index(after: a.firstIndex(of: "-")!)...]) : ""
        let pb = b.contains("-") ? String(b[b.index(after: b.firstIndex(of: "-")!)...]) : ""
        if pa.isEmpty || pb.isEmpty { return pb.count - pa.count < 0 ? -1 : (pb.count - pa.count > 0 ? 1 : 0) }
        let ia = pa.components(separatedBy: "."), ib = pb.components(separatedBy: ".")
        for i in 0..<min(ia.count, ib.count) {
            let x = Int(ia[i]), y = Int(ib[i])
            if let x = x, let y = y {
                if x != y { return x < y ? -1 : 1 }
            } else if x != nil {
                return -1
            } else if y != nil {
                return 1
            } else {
                let order = ia[i].compare(ib[i])
                if order != .orderedSame { return order == .orderedAscending ? -1 : 1 }
            }
        }
        if ia.count == ib.count { return 0 }
        return ia.count < ib.count ? -1 : 1
    }

    /// The newest release for someone on `current`. Betas are only offered to people on a beta.
    public static func newestFor(current: String, tags: [String]) -> String? {
        let currentIsBeta = current.contains("-")
        return tags.filter { isValidTag($0) && (currentIsBeta || !$0.contains("-")) }
            .max { compare($0, $1) < 0 }
    }
}
