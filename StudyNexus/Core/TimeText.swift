import Foundation

/// Formatting and parsing helpers that mirror `TimeFormatter.kt` (doc 02 §8).
public enum TimeText {
    private static let fmt24: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "HH:mm"; f.timeZone = .utc; return f
    }()
    private static let fmt12: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "h:mm a"; f.timeZone = .utc; return f
    }()
    private static let dayFmt: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "d MMM yyyy"; f.timeZone = .utc; return f
    }()
    private static let dayTimeFmt: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "d MMM yyyy"; f.timeZone = .utc; return f
    }()

    /// Formats a UTC timestamp for the user, e.g. "25 Dec 2026, 2:30 PM".
    public static func formatTimestamp(_ utc: String, timezone: String, timeFormat: String) -> String {
        let zone = TimeZone.validated(timezone)
        let clipped = String(utc.prefix(19)).replacingOccurrences(of: " ", with: "T") + "Z"
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime]
        guard let date = parser.date(from: clipped) else { return utc }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let local = LocalDate(date: date, timeZone: zone)
        let dayText = dayFmt.string(from: local.utcDate)
        let timeText: String
        if timeFormat == "24h" {
            timeText = fmt24.string(from: shifted(date, to: zone))
        } else {
            timeText = fmt12.string(from: shifted(date, to: zone))
        }
        return "\(dayText), \(timeText)"
    }

    /// Renders a Date's wall-clock time in `zone` using a UTC formatter on shifted components.
    private static func shifted(_ date: Date, to zone: TimeZone) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .utc
        return utc.date(from: c) ?? date
    }

    /// Formats "HH:mm" as 12h/24h ("24:00" is kept).
    public static func formatTime(_ hhmm: String, _ timeFormat: String) -> String {
        let trimmed = hhmm.trimmingCharacters(in: .whitespaces)
        if trimmed == "24:00" { return timeFormat == "24h" ? "24:00" : "12:00 AM" }
        guard let (h, m) = parseStrictHHMM(trimmed) else { return hhmm }
        if timeFormat == "24h" { return String(format: "%02d:%02d", h, m) }
        let suffix = h >= 12 ? "PM" : "AM"
        let h12 = h % 12 == 0 ? 12 : h % 12
        return String(format: "%d:%02d %@", h12, m, suffix)
    }

    public static func formatRange(_ start: String, _ end: String, _ timeFormat: String) -> String {
        if start == end { return formatTime(start, timeFormat) }
        return "\(formatTime(start, timeFormat))–\(formatTime(end, timeFormat))"
    }

    /// Formats seconds as MM:SS under one hour, HH:MM:SS from 3600 s.
    public static func formatClock(_ totalSecs: Int) -> String {
        let safe = max(0, totalSecs)
        let hours = safe / 3600
        let mins = (safe % 3600) / 60
        let secs = safe % 60
        return hours > 0 ? String(format: "%02d:%02d:%02d", hours, mins, secs) : String(format: "%02d:%02d", mins, secs)
    }

    /// Flexible user time input: "9", "930", "1430", "230p", "9:30 am", "21:05".
    public static func parseSmartTime(_ raw: String, _ timeFormat: String, forcePm: Bool? = nil) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty { return nil }
        let hasAm = trimmed.hasSuffix("a") || trimmed.hasSuffix("am")
        let hasPm = trimmed.hasSuffix("p") || trimmed.hasSuffix("pm")
        var cleaned = trimmed
        for suffix in ["am", "pm", "a", "p"] where cleaned.hasSuffix(suffix) {
            cleaned = String(cleaned.dropLast(suffix.count))
            break
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        if cleaned.isEmpty { return nil }

        var hourRaw: Int
        var minRaw: Int
        if cleaned.contains(":") {
            let parts = cleaned.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2,
                  let h = Int(parts[0].trimmingCharacters(in: .whitespaces)),
                  let m = Int(parts[1].trimmingCharacters(in: .whitespaces)),
                  parts[0].allSatisfy({ $0.isNumber || $0 == " " }), parts[1].allSatisfy({ $0.isNumber || $0 == " " })
            else { return nil }
            hourRaw = h; minRaw = m
        } else {
            let digits = cleaned.filter { $0.isNumber }
            if digits.isEmpty || digits.count > 4 { return nil }
            switch digits.count {
            case 1, 2: hourRaw = Int(digits) ?? 0; minRaw = 0
            case 3:
                let chars = Array(digits)
                hourRaw = Int(String(chars[0])) ?? 0
                minRaw = Int(String(chars[1...2])) ?? 0
            default:
                let chars = Array(digits)
                hourRaw = Int(String(chars[0...1])) ?? 0
                minRaw = Int(String(chars[2...3])) ?? 0
            }
        }
        guard (0...59).contains(minRaw) else { return nil }
        let hour24: Int
        if hasPm && (1...11).contains(hourRaw) { hour24 = hourRaw + 12 }
        else if hasPm && hourRaw == 12 { hour24 = 12 }
        else if hasAm && hourRaw == 12 { hour24 = 0 }
        else if hasAm && (1...11).contains(hourRaw) { hour24 = hourRaw }
        else if !hasAm && !hasPm && timeFormat == "12h" && forcePm == true && (1...11).contains(hourRaw) { hour24 = hourRaw + 12 }
        else if !hasAm && !hasPm && timeFormat == "12h" && forcePm == false && hourRaw == 12 { hour24 = 0 }
        else if (0...23).contains(hourRaw) { hour24 = hourRaw }
        else { return nil }
        return String(format: "%02d:%02d", hour24, minRaw)
    }

    /// Infers AM/PM from inputs like "2340", "14:30", "0015" or explicit suffixes.
    public static func inferMeridiemPm(_ raw: String) -> Bool? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty { return nil }
        if trimmed.hasSuffix("p") || trimmed.hasSuffix("pm") { return true }
        if trimmed.hasSuffix("a") || trimmed.hasSuffix("am") { return false }
        let cleaned = trimmed.filter { $0.isNumber || $0 == ":" }
        if cleaned.isEmpty { return nil }
        let hourRaw: Int
        if cleaned.contains(":") {
            guard let h = Int(cleaned.split(separator: ":", omittingEmptySubsequences: false).first ?? "") else { return nil }
            hourRaw = h
        } else {
            switch cleaned.count {
            case 1, 2: guard let v = Int(cleaned) else { return nil }; hourRaw = v
            case 3: guard let v = Int(String(cleaned.prefix(1))) else { return nil }; hourRaw = v
            case 4: guard let v = Int(String(cleaned.prefix(2))) else { return nil }; hourRaw = v
            default: return nil
            }
        }
        if (12...23).contains(hourRaw) { return true }
        if hourRaw == 0 { return false }
        return nil
    }

    /// True when the first strong directional character is right-to-left (Hebrew/Arabic/Persian/Urdu…).
    public static func isRtlText(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            let v = scalar.value
            // Skip digits and neutral punctuation before deciding.
            if (0x0660...0x0669).contains(v) || (0x06F0...0x06F9).contains(v) { continue }
            if v == 0x060C || v == 0x061B || v == 0x061F || v == 0x066A || v == 0x066B || v == 0x066C || v == 0x06D4 { continue }
            if (0x0590...0x05FF).contains(v) || (0x0600...0x06FF).contains(v) || (0x0700...0x074F).contains(v)
                || (0x0750...0x077F).contains(v) || (0x0780...0x07BF).contains(v) || (0x07C0...0x08FF).contains(v)
                || (0xFB1D...0xFDFF).contains(v) || (0xFE70...0xFEFF).contains(v) {
                return true
            }
            let category = scalar.properties.generalCategory
            if category == .uppercaseLetter || category == .lowercaseLetter || category == .titlecaseLetter || category == .otherLetter {
                return false
            }
        }
        return false
    }

    /// True when `endHhMm` is strictly in the past for today in `timezone`.
    public static func isEndTimePast(_ endHhMm: String, _ timezone: String) -> Bool {
        guard let (eh, em) = parseStrictHHMM(endHhMm.trimmingCharacters(in: .whitespaces)) else { return false }
        let zone = TimeZone.validated(timezone)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let now = cal.dateComponents([.hour, .minute], from: Date())
        let nowMinutes = (now.hour ?? 0) * 60 + (now.minute ?? 0)
        return nowMinutes > eh * 60 + em
    }

    /// "50" -> 50 minutes, "1:30" -> 90 minutes, clamped 1...480.
    public static func parseClockMinutes(_ text: String) -> Int? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return nil }
        var nums: [Int] = []
        for p in parts {
            guard let v = Int(p) else { return nil }
            nums.append(v)
        }
        let minutes: Int
        if nums.count == 1 {
            minutes = nums[0]
        } else if nums.count == 2, (0...59).contains(nums[1]) {
            minutes = nums[0] * 60 + nums[1]
        } else {
            return nil
        }
        return min(max(minutes, 1), 480)
    }

    /// e.g. "organic-chemistry" (file export name), max 80 chars, fallback "roadmap".
    public static func fileSlug(_ name: String) -> String {
        let lowered = name.lowercased()
        var out = ""
        var lastDash = false
        for ch in lowered {
            if ch.isLetter || ch.isNumber || ch.unicodeScalars.allSatisfy({ $0.properties.generalCategory == .nonspacingMark || $0.properties.generalCategory == .spacingMark }) {
                out.append(ch)
                lastDash = false
            } else if !lastDash {
                out.append("-")
                lastDash = true
            }
        }
        out = out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        out = String(out.prefix(80))
        return out.isEmpty ? "roadmap" : out
    }

    /// Formats "HH:mm" from a Date in a zone, for lists.
    public static func hhmm(_ date: Date, in zone: TimeZone) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let c = cal.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }
}

/// Strict two-digit `HH:mm` parser.
public func parseStrictHHMM(_ raw: String) -> (Int, Int)? {
    let parts = raw.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 2, parts[0].count == 2, parts[1].count == 2,
          let h = Int(parts[0]), let m = Int(parts[1]), (0...23).contains(h), (0...59).contains(m) else { return nil }
    return (h, m)
}
