import Foundation

/// The text is not a calendar, or none of its events can be read.
public struct IcsException: Error, LocalizedError, Equatable {
    public let message: String
    public var errorDescription: String? { message }
    public init(_ message: String) { self.message = message }
}

/// A date or time as the calendar wrote it, before it is moved to the user's time zone.
public enum IcsDateTime: Equatable, Sendable {
    case allDay(LocalDate)
    case utc(Date)
    case zoned(LocalDateTime, TimeZone)
    case floating(LocalDateTime)

    public static func == (lhs: IcsDateTime, rhs: IcsDateTime) -> Bool {
        switch (lhs, rhs) {
        case (.allDay(let a), .allDay(let b)): return a == b
        case (.utc(let a), .utc(let b)): return a == b
        case (.zoned(let a, let za), .zoned(let b, let zb)): return a == b && za.identifier == zb.identifier
        case (.floating(let a), .floating(let b)): return a == b
        default: return false
        }
    }
}

public struct IcsEvent: Equatable, Sendable {
    public var uid: String
    public var summary: String
    public var description: String?
    public var location: String?
    public var start: IcsDateTime
    public var end: IcsDateTime?
    public var duration: TimeInterval?
    public var rrule: String?
    public var exdates: [IcsDateTime]
    public var cancelled: Bool
    /// Set on a changed date of a repeating event: the start it had before.
    public var recurrenceId: IcsDateTime?
    public var sequence: Int64
    public var rule: RepeatSpec?

    public var isAllDay: Bool {
        if case .allDay = start { return true }
        return false
    }

    public init(uid: String, summary: String, description: String? = nil, location: String? = nil, start: IcsDateTime, end: IcsDateTime? = nil, duration: TimeInterval? = nil, rrule: String? = nil, exdates: [IcsDateTime] = [], cancelled: Bool = false, recurrenceId: IcsDateTime? = nil, sequence: Int64 = 0, rule: RepeatSpec? = nil) {
        self.uid = uid
        self.summary = summary
        self.description = description
        self.location = location
        self.start = start
        self.end = end
        self.duration = duration
        self.rrule = rrule
        self.exdates = exdates
        self.cancelled = cancelled
        self.recurrenceId = recurrenceId
        self.sequence = sequence
        self.rule = rule
    }
}

/// Events read from an `.ics` file, with the number that could not be read.
public struct ParsedCalendar: Equatable, Sendable {
    public var events: [IcsEvent]
    public var skipped: Int

    public func describe() -> String {
        let count = "\(events.count) event\(events.count == 1 ? "" : "s")"
        switch skipped {
        case 0: return count
        case 1: return "\(count); 1 couldn't be read and was skipped"
        default: return "\(count); \(skipped) couldn't be read and were skipped"
        }
    }
}

/// One day of an event, in the user's time zone.
public struct IcsOccurrence: Equatable, Identifiable, Sendable {
    public var uid: String
    public var title: String
    public var localDate: LocalDate
    public var startTime: String
    /// "24:00" when the event runs to midnight or beyond.
    public var endTime: String
    public var isAllDay: Bool
    public var location: String?
    /// True on the second and later days of an event that spans several days.
    public var isContinuation: Bool
    /// Unique within one expansion.
    public var id: String

    public init(uid: String, title: String, localDate: LocalDate, startTime: String, endTime: String, isAllDay: Bool, location: String? = nil, isContinuation: Bool = false, id: String? = nil) {
        self.uid = uid
        self.title = title
        self.localDate = localDate
        self.startTime = startTime
        self.endTime = endTime
        self.isAllDay = isAllDay
        self.location = location
        self.isContinuation = isContinuation
        self.id = id ?? uid
    }

    public var coversWholeDay: Bool {
        isAllDay || (startTime == "00:00" && endTime == "24:00")
    }
}

public enum RepeatFreq: String, Sendable {
    case daily = "DAILY"
    case weekly = "WEEKLY"
    case monthly = "MONTHLY"
    case yearly = "YEARLY"
}

/// A parsed `RRULE`. Weekdays are ISO numbers (1 = Monday … 7 = Sunday).
public struct RepeatSpec: Equatable, Sendable {
    public var freq: RepeatFreq
    public var interval: Int
    public var count: Int?
    public var until: IcsDateTime?
    public var byDay: [(position: Int?, weekday: Int)]
    public var byMonthDay: [Int]
    public var byMonth: [Int]
    public var weekStart: Int

    public static func == (lhs: RepeatSpec, rhs: RepeatSpec) -> Bool {
        lhs.freq == rhs.freq && lhs.interval == rhs.interval && lhs.count == rhs.count && lhs.until == rhs.until
            && lhs.byDay.count == rhs.byDay.count && zip(lhs.byDay, rhs.byDay).allSatisfy { $0.position == $1.position && $0.weekday == $1.weekday }
            && lhs.byMonthDay == rhs.byMonthDay && lhs.byMonth == rhs.byMonth && lhs.weekStart == rhs.weekStart
    }
}

/// Reads `.ics` calendars and lists their events by day (follows the desktop `calendar.rs`).
public enum IcsEngine {
    private static let maxRepeats = 20_000
    private static let maxInterval = 10_000
    private static let maxDuration: TimeInterval = 100 * 366 * 86_400

    private struct Unreadable: Error {}

    // MARK: Reading

    public static func unfoldLines(_ raw: String) -> [String] {
        var normalized = raw
        if normalized.hasPrefix("\u{FEFF}") { normalized.removeFirst() }
        normalized = normalized.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var result: [String] = []
        for line in normalized.components(separatedBy: "\n") {
            if (line.hasPrefix(" ") || line.hasPrefix("\t")) && !result.isEmpty {
                result[result.count - 1] += String(line.dropFirst())
            } else {
                result.append(line)
            }
        }
        return result
    }

    public static func parseIcs(_ raw: String) throws -> [IcsEvent] {
        try parseCalendar(raw).events
    }

    /// Reads every event, skipping and counting the ones that cannot be read.
    public static func parseCalendar(_ raw: String) throws -> ParsedCalendar {
        let lines = unfoldLines(raw).map { $0.trimmingCharacters(in: .whitespaces) }
        let hasCalendar = lines.contains { $0.caseInsensitiveCompare("BEGIN:VCALENDAR") == .orderedSame || $0.caseInsensitiveCompare("BEGIN:VEVENT") == .orderedSame }
        if !hasCalendar {
            throw IcsException("This isn't a calendar (.ics) file.")
        }

        var events: [IcsEvent] = []
        var skipped = 0
        var current: EventBuilder?
        var nested = 0
        for line in lines {
            if line.isEmpty { continue }
            if line.caseInsensitiveCompare("BEGIN:VEVENT") == .orderedSame {
                current = EventBuilder()
                nested = 0
            } else if line.caseInsensitiveCompare("END:VEVENT") == .orderedSame {
                if let builder = current {
                    if let event = builder.build(index: events.count) { events.append(event) } else { skipped += 1 }
                }
                current = nil
            } else if current == nil {
                continue
            } else if line.uppercased().hasPrefix("BEGIN:") {
                nested += 1
            } else if line.uppercased().hasPrefix("END:") {
                nested = max(0, nested - 1)
            } else if nested == 0 {
                current?.read(line)
            }
        }
        if events.isEmpty && skipped > 0 {
            throw IcsException("None of the events in this calendar could be read.")
        }
        return ParsedCalendar(events: events, skipped: skipped)
    }

    private final class EventBuilder {
        private var uid: String?
        private var summary: String?
        private var description: String?
        private var location: String?
        private var start: IcsDateTime?
        private var end: IcsDateTime?
        private var duration: TimeInterval?
        private var rrule: String?
        private var rule: RepeatSpec?
        private var exdates: [IcsDateTime] = []
        private var cancelled = false
        private var recurrenceId: IcsDateTime?
        private var sequence: Int64 = 0
        private var failed = false

        func read(_ line: String) {
            guard let colon = IcsEngine.contentColon(line) else { return }
            let value = String(line[line.index(after: colon)...])
            let left = String(line[..<colon])
            let parts = left.components(separatedBy: ";")
            var params: [String: String] = [:]
            for param in parts.dropFirst() {
                guard let eq = param.firstIndex(of: "=") else { continue }
                let key = String(param[..<eq]).trimmingCharacters(in: .whitespaces).uppercased()
                var val = String(param[param.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                if val.hasPrefix("\"") && val.hasSuffix("\"") && val.count >= 2 {
                    val = String(val.dropFirst().dropLast())
                }
                params[key] = val
            }
            let name = (parts.first ?? "").trimmingCharacters(in: .whitespaces).uppercased()
            do {
                switch name {
                case "UID": uid = IcsEngine.unescapeText(value)
                case "SUMMARY": summary = IcsEngine.unescapeText(value)
                case "DESCRIPTION":
                    let text = IcsEngine.unescapeText(value)
                    if !text.isEmpty { description = text }
                case "LOCATION":
                    let text = IcsEngine.unescapeText(value)
                    if !text.isEmpty { location = text }
                case "STATUS":
                    if value.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare("CANCELLED") == .orderedSame { cancelled = true }
                case "DTSTART": start = try IcsEngine.parseDateTime(value, params: params)
                case "DTEND": end = try IcsEngine.parseDateTime(value, params: params)
                case "DURATION": duration = try IcsEngine.parseDuration(value)
                case "RRULE":
                    let trimmed = value.trimmingCharacters(in: .whitespaces)
                    rrule = trimmed
                    rule = try IcsEngine.parseRule(trimmed)
                case "RECURRENCE-ID": recurrenceId = try IcsEngine.parseDateTime(value, params: params)
                case "SEQUENCE": sequence = Int64(value.trimmingCharacters(in: .whitespaces)) ?? 0
                case "EXDATE":
                    for piece in value.components(separatedBy: ",") where !piece.trimmingCharacters(in: .whitespaces).isEmpty {
                        exdates.append(try IcsEngine.parseDateTime(piece, params: params))
                    }
                default: break
                }
            } catch {
                failed = true
            }
        }

        func build(index: Int) -> IcsEvent? {
            guard !failed, let start = start else { return nil }
            let resolvedUid = uid ?? "ics-event-\(index)"
            let trimmedSummary = summary?.trimmingCharacters(in: .whitespaces) ?? ""
            return IcsEvent(
                uid: resolvedUid,
                summary: trimmedSummary.isEmpty ? "Busy" : summary!,
                description: description,
                location: location,
                start: start,
                end: end,
                duration: duration,
                rrule: rrule,
                exdates: exdates,
                cancelled: cancelled,
                recurrenceId: recurrenceId,
                sequence: sequence,
                rule: rule
            )
        }
    }

    /// The colon that ends the property name. Quoted parameters may hold others.
    private static func contentColon(_ line: String) -> String.Index? {
        var quoted = false
        var idx = line.startIndex
        while idx < line.endIndex {
            let ch = line[idx]
            if ch == "\"" { quoted.toggle() }
            if ch == ":" && !quoted { return idx }
            idx = line.index(after: idx)
        }
        return nil
    }

    private static func unescapeText(_ raw: String) -> String {
        var out = ""
        let chars = Array(raw)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            i += 1
            if ch != "\\" || i == chars.count {
                out.append(ch)
                continue
            }
            let next = chars[i]
            i += 1
            switch next {
            case "n", "N": out.append("\n")
            case "\\", ",", ";": out.append(next)
            default: out.append("\\"); out.append(next)
            }
        }
        return out
    }

    private static func digits(_ text: String) -> Int? {
        guard !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(text)
    }

    private static func parseDateTime(_ raw: String, params: [String: String] = [:]) throws -> IcsDateTime {
        let value = Array(raw.trimmingCharacters(in: .whitespaces))
        guard value.count >= 8 else { throw Unreadable() }
        guard let year = digits(String(value[0..<4])), let month = digits(String(value[4..<6])),
              let day = digits(String(value[6..<8])),
              let date = LocalDate(String(format: "%04d-%02d-%02d", year, month, day)) else { throw Unreadable() }
        if value.count == 8 { return .allDay(date) }
        if params["VALUE"]?.uppercased() == "DATE" { throw Unreadable() }
        let isUtc = value.last == "Z"
        var time = Array(value.dropFirst(8))
        if isUtc { time.removeLast() }
        guard time.count == 7, time[0] == "T" else { throw Unreadable() }
        guard let hour = digits(String(time[1..<3])), let minute = digits(String(time[3..<5])),
              let rawSecond = digits(String(time[5..<7])) else { throw Unreadable() }
        let second = rawSecond == 60 ? 59 : rawSecond
        guard (0...23).contains(hour), (0...59).contains(minute), (0...59).contains(second) else { throw Unreadable() }
        let local = LocalDateTime(date: date, hour: hour, minute: minute, second: second)
        if isUtc { return .utc(local.instant(in: .utc)) }
        if let tzid = params["TZID"], let zone = resolveZone(tzid) { return .zoned(local, zone) }
        return .floating(local)
    }

    /// Resolves an IANA name, a Windows name, or an IANA name behind a vendor prefix.
    private static func resolveZone(_ raw: String) -> TimeZone? {
        let name = raw.trimmingCharacters(in: .whitespaces)
        if let z = ianaZone(name) { return z }
        if let z = WindowsZones.zone(name) { return z }
        for (idx, ch) in name.enumerated() where ch == "/" {
            let sub = String(name.dropFirst(idx + 1))
            if let z = ianaZone(sub) { return z }
        }
        return nil
    }

    private static func ianaZone(_ name: String) -> TimeZone? {
        if name.caseInsensitiveCompare("UTC") == .orderedSame { return .utc }
        if name == "EST" { return TimeZone(secondsFromGMT: -5 * 3600) }
        if name == "MST" { return TimeZone(secondsFromGMT: -7 * 3600) }
        if name == "HST" { return TimeZone(secondsFromGMT: -10 * 3600) }
        return TimeZone(identifier: name)
    }

    private static func parseDuration(_ raw: String) throws -> TimeInterval {
        var text = raw.trimmingCharacters(in: .whitespaces)
        let negative = text.hasPrefix("-")
        if text.hasPrefix("-") || text.hasPrefix("+") { text.removeFirst() }
        guard text.hasPrefix("P") else { throw Unreadable() }
        var seconds: Int64 = 0
        var inTime = false
        var number = ""
        for ch in text.dropFirst() {
            if ch == "T" { inTime = true; continue }
            if ch.isASCII && ch.isNumber { number.append(ch); continue }
            guard let amount = Int64(number) else { throw Unreadable() }
            number = ""
            let unit: Int64
            switch (inTime, ch) {
            case (false, "W"): unit = 7 * 86_400
            case (false, "D"): unit = 86_400
            case (true, "H"): unit = 3_600
            case (true, "M"): unit = 60
            case (true, "S"): unit = 1
            default: throw Unreadable()
            }
            let (product, overflow1) = amount.multipliedReportingOverflow(by: unit)
            let (sum, overflow2) = seconds.addingReportingOverflow(product)
            if overflow1 || overflow2 { throw Unreadable() }
            seconds = sum
        }
        if !number.isEmpty { throw Unreadable() }
        let duration = TimeInterval(seconds)
        if duration > maxDuration { throw Unreadable() }
        return negative ? -duration : duration
    }

    private static func parseRule(_ raw: String) throws -> RepeatSpec {
        var parts: [String: String] = [:]
        for piece in raw.components(separatedBy: ";") where !piece.isEmpty {
            let comps = piece.components(separatedBy: "=")
            guard comps.count >= 2 else { throw Unreadable() }
            let key = comps[0].trimmingCharacters(in: .whitespaces).uppercased()
            let value = comps.dropFirst().joined(separator: "=").trimmingCharacters(in: .whitespaces).uppercased()
            parts[key] = value
        }
        func numbers(_ key: String) throws -> [Int] {
            guard let raw = parts[key] else { return [] }
            return try raw.components(separatedBy: ",").map { token in
                guard let v = Int(token.trimmingCharacters(in: .whitespaces)) else { throw Unreadable() }
                return v
            }
        }
        guard let freqRaw = parts["FREQ"], let freq = RepeatFreq(rawValue: freqRaw) else { throw Unreadable() }
        var interval = 1
        if let rawInterval = parts["INTERVAL"] {
            guard let n = Int(rawInterval), n >= 0 else { throw Unreadable() }
            interval = min(max(n, 1), maxInterval)
        }
        var count: Int?
        if let rawCount = parts["COUNT"] {
            guard let n = Int(rawCount), n >= 0 else { throw Unreadable() }
            count = n
        }
        var until: IcsDateTime?
        if let rawUntil = parts["UNTIL"] {
            until = try parseDateTime(rawUntil)
        }
        var byDay: [(position: Int?, weekday: Int)] = []
        if let rawByDay = parts["BYDAY"] {
            byDay = try rawByDay.components(separatedBy: ",").map { try parseByDay($0.trimmingCharacters(in: .whitespaces)) }
        }
        let byMonthDay = try numbers("BYMONTHDAY")
        let byMonth = try numbers("BYMONTH")
        var weekStart = 1
        if let rawWkst = parts["WKST"] {
            weekStart = try parseByDay(rawWkst).weekday
        }
        return RepeatSpec(freq: freq, interval: interval, count: count, until: until, byDay: byDay, byMonthDay: byMonthDay, byMonth: byMonth, weekStart: weekStart)
    }

    private static func parseByDay(_ token: String) throws -> (position: Int?, weekday: Int) {
        guard token.count >= 2 else { throw Unreadable() }
        let suffix = String(token.suffix(2))
        let weekday: Int
        switch suffix {
        case "MO": weekday = 1
        case "TU": weekday = 2
        case "WE": weekday = 3
        case "TH": weekday = 4
        case "FR": weekday = 5
        case "SA": weekday = 6
        case "SU": weekday = 7
        default: throw Unreadable()
        }
        let prefix = String(token.dropLast(2))
        if prefix.isEmpty { return (nil, weekday) }
        guard let pos = Int(prefix) else { throw Unreadable() }
        return (pos, weekday)
    }

    // MARK: Listing by day

    /// Lists events once for each day they cover from `rangeStart` to `rangeEnd`, leaving out
    /// cancelled ones and replacing repeats that were moved.
    public static func expandForRange(events: [IcsEvent], rangeStart: LocalDate, rangeEnd: LocalDate, timezone: String) -> [IcsOccurrence] {
        if rangeEnd < rangeStart { return [] }
        let userZone = TimeZone(identifier: timezone) ?? .utc
        let window = Window(first: rangeStart, last: rangeEnd, zone: userZone)

        let series = events.filter { $0.recurrenceId == nil }
        let changedDates = events.filter { $0.recurrenceId != nil }
        let live = series.filter { !$0.cancelled }
        let cancelledUids = Set(series.map { $0.uid }).subtracting(Set(live.map { $0.uid }))

        // Changed dates by series. The latest revision of each one wins.
        var changes: [String: [Date: IcsEvent]] = [:]
        var uidOrder: [String] = []
        for event in changedDates {
            guard let recId = event.recurrenceId else { continue }
            let original = toInstant(recId, userZone)
            if changes[event.uid] == nil { changes[event.uid] = [:]; uidOrder.append(event.uid) }
            if let latest = changes[event.uid]?[original] {
                if event.sequence >= latest.sequence { changes[event.uid]?[original] = event }
            } else {
                changes[event.uid]?[original] = event
            }
        }

        for event in live {
            let changed = (changes[event.uid] ?? [:]).values.compactMap { $0.recurrenceId }
            expandSeries(event, changed: changed, window: window)
        }
        for uid in uidOrder where !cancelledUids.contains(uid) {
            guard let byDate = changes[uid] else { continue }
            for (original, event) in byDate {
                if event.cancelled { continue }
                let (start, length) = span(event, userZone)
                window.add(event, id: "\(uid)-moved-\(IsoTime.string(original))", start: start, length: length)
            }
        }
        return window.found.sorted { a, b in
            if a.localDate != b.localDate { return a.localDate < b.localDate }
            if a.startTime != b.startTime { return a.startTime < b.startTime }
            if a.title != b.title { return a.title < b.title }
            return a.id < b.id
        }
    }

    private enum EventStart {
        case day(LocalDate)
        case at(Date)
    }

    private final class Window {
        let first: LocalDate
        let last: LocalDate
        let zone: TimeZone
        var found: [IcsOccurrence] = []

        init(first: LocalDate, last: LocalDate, zone: TimeZone) {
            self.first = first; self.last = last; self.zone = zone
        }

        /// Adds one entry for each visible day the event covers. Its end is exclusive.
        func add(_ event: IcsEvent, id: String, start: EventStart, length: TimeInterval) {
            let firstDay: LocalDate
            let lastDay: LocalDate
            var startTime = "00:00"
            var endsAt: LocalDateTime?
            switch start {
            case .day(let date):
                let days = max(Int(length / 86_400), 1)
                firstDay = date
                lastDay = date.plusDays(days - 1)
            case .at(let instant):
                let end = instant.addingTimeInterval(length)
                let lastMoment = length > 0 ? end.addingTimeInterval(-1) : end
                let local = IcsEngine.localDateTime(instant, in: zone)
                firstDay = LocalDate(date: instant, timeZone: zone)
                lastDay = LocalDate(date: lastMoment, timeZone: zone)
                startTime = String(format: "%02d:%02d", local.hour, local.minute)
                endsAt = IcsEngine.localDateTime(end, in: zone)
            }

            var day = max(firstDay, first)
            let finalDay = min(lastDay, last)
            while !(day > finalDay) {
                let dayIndex = firstDay.days(until: day)
                let endTime: String
                if let endsAt = endsAt {
                    if endsAt.date > day { endTime = "24:00" } else { endTime = String(format: "%02d:%02d", endsAt.hour, endsAt.minute) }
                } else {
                    endTime = "23:59"
                }
                found.append(IcsOccurrence(
                    uid: event.uid,
                    title: event.summary,
                    localDate: day,
                    startTime: dayIndex > 0 ? "00:00" : startTime,
                    endTime: endTime,
                    isAllDay: event.isAllDay,
                    location: event.location,
                    isContinuation: dayIndex > 0,
                    id: dayIndex > 0 ? "\(id)-day\(dayIndex + 1)" : id
                ))
                day = day.plusDays(1)
            }
        }
    }

    /// The start and length of an event. All-day events last at least one day.
    private static func span(_ event: IcsEvent, _ userZone: TimeZone) -> (EventStart, TimeInterval) {
        switch event.start {
        case .allDay(let date):
            var days: Int
            if let end = event.end {
                switch end {
                case .allDay(let endDate):
                    days = date.days(until: endDate)
                default:
                    let endDate = LocalDate(date: toInstant(end, userZone), timeZone: userZone)
                    days = date.days(until: endDate)
                }
            } else if let duration = event.duration {
                days = Int(duration / 86_400)
            } else {
                days = 1
            }
            return (.day(date), TimeInterval(max(days, 1) * 86_400))
        default:
            let at = toInstant(event.start, userZone)
            var length: TimeInterval = 0
            if let end = event.end {
                length = toInstant(end, userZone).timeIntervalSince(at)
            } else if let duration = event.duration {
                length = duration
            }
            return (.at(at), max(length, 0))
        }
    }

    /// Adds an event and its repeats, leaving out excluded dates and those in `changed`.
    private static func expandSeries(_ event: IcsEvent, changed: [IcsDateTime], window: Window) {
        let userZone = window.zone
        let (firstStart, length) = span(event, userZone)
        guard let rule = event.rule else {
            window.add(event, id: event.uid, start: firstStart, length: length)
            return
        }

        // Repeats keep the wall-clock time of the event's own zone.
        let eventZone: TimeZone
        let anchor: LocalDateTime
        switch event.start {
        case .zoned(let local, let zone):
            eventZone = zone; anchor = local
        case .floating(let local):
            eventZone = userZone; anchor = local
        case .utc(let instant):
            eventZone = .utc; anchor = localDateTime(instant, in: .utc)
        case .allDay(let date):
            eventZone = userZone; anchor = LocalDateTime(date: date)
        }

        var hiddenDays = Set<LocalDate>()
        var hiddenTimes = Set<Date>()
        for date in event.exdates + changed {
            if case .allDay(let d) = date {
                hiddenDays.insert(d)
                continue
            }
            if !event.isAllDay {
                hiddenTimes.insert(toInstant(date, eventZone))
            }
            switch date {
            case .zoned(let local, _): hiddenDays.insert(local.date)
            case .floating(let local): hiddenDays.insert(local.date)
            case .utc(let instant): hiddenDays.insert(LocalDate(date: instant, timeZone: userZone))
            case .allDay: break
            }
        }

        var untilLimit: Date?
        if let limit = rule.until {
            if case .allDay(let d) = limit {
                untilLimit = LocalDateTime(date: d, hour: 23, minute: 59, second: 59).instant(in: userZone)
            } else {
                untilLimit = toInstant(limit, userZone)
            }
        }
        // One day of slack on each side covers any difference between the two zones.
        var lastDate = window.last.plusDays(1)
        if let untilLimit = untilLimit {
            lastDate = min(lastDate, LocalDate(date: untilLimit, timeZone: eventZone))
        }
        let firstDate = window.first.plusDays(-(Int(length / 86_400) + 2))

        for date in repeatDates(start: anchor.date, rule: rule, last: lastDate) {
            if date < firstDate { continue }
            let at = LocalDateTime(date: date, hour: anchor.hour, minute: anchor.minute, second: anchor.second).instant(in: eventZone)
            if let untilLimit = untilLimit, at > untilLimit { break }
            if hiddenDays.contains(date) || hiddenTimes.contains(at) { continue }
            let start: EventStart = event.isAllDay ? .day(date) : .at(at)
            window.add(event, id: "\(event.uid)-\(basicDate(date))", start: start, length: length)
        }
    }

    private static func basicDate(_ date: LocalDate) -> String {
        String(format: "%04d%02d%02d", date.year, date.month, date.day)
    }

    private static func localDateTime(_ date: Date, in zone: TimeZone) -> LocalDateTime {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return LocalDateTime(
            date: LocalDate(year: c.year ?? 1970, month: c.month ?? 1, day: c.day ?? 1),
            hour: c.hour ?? 0, minute: c.minute ?? 0, second: c.second ?? 0
        )
    }

    private static func toInstant(_ value: IcsDateTime, _ userZone: TimeZone) -> Date {
        switch value {
        case .utc(let d): return d
        case .zoned(let local, let zone): return local.instant(in: zone)
        case .floating(let local): return local.instant(in: userZone)
        case .allDay(let date): return date.startOfDay(in: userZone)
        }
    }

    /// Dates of a repeating event in order, from `start` to `last`.
    private static func repeatDates(start: LocalDate, rule: RepeatSpec, last: LocalDate) -> [LocalDate] {
        var dates: [LocalDate] = []
        let limit = min(rule.count ?? maxRepeats, maxRepeats)
        let months = rule.byMonth.isEmpty ? [start.month] : rule.byMonth
        if limit <= 0 { return [] }

        for step in 0..<maxRepeats {
            let offset = step * rule.interval
            let periodStart: LocalDate
            var candidates: [LocalDate] = []
            switch rule.freq {
            case .daily:
                let day = start.plusDays(offset)
                periodStart = day
                if matchesDay(day, rule) { candidates = [day] }
            case .weekly:
                let daysIn = ((start.isoWeekdayMon1 - rule.weekStart) % 7 + 7) % 7
                let week = start.plusDays(-daysIn).plusWeeks(offset)
                periodStart = week
                let weekdays = rule.byDay.isEmpty ? [start.isoWeekdayMon1] : rule.byDay.map { $0.weekday }
                for delta in 0...6 {
                    let candidate = week.plusDays(delta)
                    if weekdays.contains(candidate.isoWeekdayMon1) && matchesMonth(candidate, rule) {
                        candidates.append(candidate)
                    }
                }
            case .monthly:
                let month = start.firstOfMonth.plusMonths(offset)
                periodStart = month
                candidates = datesInMonth(month: month, defaultDay: start.day, rule: rule).filter { matchesMonth($0, rule) }
            case .yearly:
                let year = start.year + offset
                periodStart = LocalDate(year: year, month: 1, day: 1)
                for month in months.filter({ (1...12).contains($0) }).sorted() {
                    candidates.append(contentsOf: datesInMonth(month: LocalDate(year: year, month: month, day: 1), defaultDay: start.day, rule: rule))
                }
            }
            if periodStart > last { break }
            for date in candidates {
                if date < start { continue }
                if date > last || dates.count >= limit { return dates }
                dates.append(date)
            }
        }
        return dates
    }

    private static func matchesDay(_ date: LocalDate, _ rule: RepeatSpec) -> Bool {
        let dayOk = rule.byDay.isEmpty || rule.byDay.contains { $0.weekday == date.isoWeekdayMon1 }
        let monthDayOk = rule.byMonthDay.isEmpty || rule.byMonthDay.contains(date.day)
        return dayOk && monthDayOk && matchesMonth(date, rule)
    }

    private static func matchesMonth(_ date: LocalDate, _ rule: RepeatSpec) -> Bool {
        rule.byMonth.isEmpty || rule.byMonth.contains(date.month)
    }

    /// Dates a monthly or yearly rule picks in `month`. Months without the day are left out.
    private static func datesInMonth(month: LocalDate, defaultDay: Int, rule: RepeatSpec) -> [LocalDate] {
        let length = month.daysInMonth
        var days: [Int] = []
        if !rule.byMonthDay.isEmpty {
            days = rule.byMonthDay.map { $0 > 0 ? $0 : length + $0 + 1 }
        } else if !rule.byDay.isEmpty {
            for (position, weekday) in rule.byDay {
                let matching = (1...length).filter { d in
                    LocalDate(year: month.year, month: month.month, day: d).isoWeekdayMon1 == weekday
                }
                if position == nil || position == 0 {
                    days.append(contentsOf: matching)
                } else if let pos = position, pos > 0 {
                    if pos - 1 < matching.count && pos - 1 >= 0 { days.append(matching[pos - 1]) }
                } else if let pos = position {
                    let idx = matching.count + pos
                    if idx >= 0 && idx < matching.count { days.append(matching[idx]) }
                }
            }
        } else {
            days = [defaultDay]
        }
        let unique = Array(Set(days.filter { (1...length).contains($0) })).sorted()
        return unique.map { LocalDate(year: month.year, month: month.month, day: $0) }
    }
}
