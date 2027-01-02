import Foundation

/// Sanitized diagnostic log in Application Support (max 500 lines). URLs, tokens and paths are redacted.
final class AppLogger {
    static let shared = AppLogger()
    private let lock = NSLock()
    private let maxLines = 500

    private var fileURL: URL? {
        let fm = FileManager.default
        guard let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("StudyNexus", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("app.log")
    }

    private init() {}

    func log(_ level: String, _ tag: String, _ message: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let url = fileURL else { return }
        let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        var lines = existing.isEmpty ? [] : existing.components(separatedBy: "\n").filter { !$0.isEmpty }
        let safe = LogSanitizer.sanitize(message)
        lines.append("\(IsoTime.now()) [\(level)/\(tag)] \(safe)")
        if lines.count > maxLines { lines = Array(lines.suffix(maxLines)) }
        try? (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    func info(_ tag: String, _ message: String) { log("INFO", tag, message) }
    func error(_ tag: String, _ message: String) { log("ERROR", tag, message) }

    func readLogs() -> String {
        lock.lock()
        defer { lock.unlock() }
        guard let url = fileURL, let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty else {
            return "No diagnostic logs recorded yet."
        }
        return text
    }

    func clearLogs() {
        lock.lock()
        defer { lock.unlock() }
        guard let url = fileURL else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
