import Foundation
import CoreFoundation

// MARK: - Dynamic JSON value (ordered objects, explicit nulls, bool/int separation)

public struct JSONObjectEntry: Equatable, Sendable {
    public let key: String
    public var value: JSONValue
    public init(_ key: String, _ value: JSONValue) {
        self.key = key; self.value = value
    }
}

public struct JSONObject: Equatable, Sendable {
    public var entries: [JSONObjectEntry]

    public init(_ entries: [JSONObjectEntry] = []) {
        self.entries = entries
    }

    public init(_ dictionary: [String: JSONValue]) {
        self.entries = dictionary.keys.sorted().map { JSONObjectEntry($0, dictionary[$0]!) }
    }

    public subscript(key: String) -> JSONValue? {
        get { entries.first { $0.key == key }?.value }
        set {
            if let idx = entries.firstIndex(where: { $0.key == key }) {
                if let v = newValue { entries[idx].value = v } else { entries.remove(at: idx) }
            } else if let v = newValue {
                entries.append(JSONObjectEntry(key, v))
            }
        }
    }

    public func has(_ key: String) -> Bool { entries.contains { $0.key == key } }

    public mutating func remove(_ key: String) {
        entries.removeAll { $0.key == key }
    }
}

public enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object(JSONObject)

    // MARK: Accessors
    public var stringValue: String? { if case .string(let s) = self { return s }; return nil }
    public var intValue: Int64? {
        switch self {
        case .int(let i): return i
        case .double(let d): return Int64(d)
        default: return nil
        }
    }
    public var doubleValue: Double? {
        switch self {
        case .double(let d): return d
        case .int(let i): return Double(i)
        default: return nil
        }
    }
    public var boolValue: Bool? { if case .bool(let b) = self { return b }; return nil }
    public var arrayValue: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
    public var objectValue: JSONObject? { if case .object(let o) = self { return o }; return nil }
    public var isNull: Bool { if case .null = self { return true }; return false }

    // MARK: Parsing

    public static func parse(_ data: Data) throws -> JSONValue {
        let any = try JSONSerialization.jsonObject(with: data, options: [])
        return from(any)
    }

    public static func parse(_ string: String) throws -> JSONValue {
        guard let data = string.data(using: .utf8) else {
            throw BackupError("This file isn't a StudyNexus file, or it's damaged.")
        }
        return try parse(data)
    }

    public static func from(_ any: Any) -> JSONValue {
        if any is NSNull { return .null }
        if let s = any as? String { return .string(s) }
        if let n = any as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            let d = n.doubleValue
            let type = String(cString: n.objCType)
            if type == "d" || type == "f" {
                if d == d.rounded() && abs(d) < 9_000_000_000_000_000 { return .int(n.int64Value) }
                return .double(d)
            }
            return .int(n.int64Value)
        }
        if let arr = any as? [Any] { return .array(arr.map { from($0) }) }
        if let dict = any as? [String: Any] {
            return .object(JSONObject(dict.keys.sorted().map { JSONObjectEntry($0, from(dict[$0]!)) }))
        }
        return .null
    }

    // MARK: Serialising

    public func serialized(pretty: Bool = false, indent: Int = 0) -> String {
        switch self {
        case .null: return "null"
        case .bool(let b): return b ? "true" : "false"
        case .int(let i): return String(i)
        case .double(let d):
            if d.isFinite && d == d.rounded() && abs(d) < 9_000_000_000_000_000 { return String(Int64(d)) + ".0" }
            return String(d)
        case .string(let s): return JSONValue.escape(s)
        case .array(let arr):
            if arr.isEmpty { return "[]" }
            if !pretty { return "[" + arr.map { $0.serialized(pretty: false) }.joined(separator: ",") + "]" }
            let pad = String(repeating: "  ", count: indent + 1)
            let closePad = String(repeating: "  ", count: indent)
            return "[\n" + arr.map { pad + $0.serialized(pretty: true, indent: indent + 1) }.joined(separator: ",\n") + "\n" + closePad + "]"
        case .object(let obj):
            if obj.entries.isEmpty { return "{}" }
            if !pretty {
                return "{" + obj.entries.map { JSONValue.escape($0.key) + ":" + $0.value.serialized(pretty: false) }.joined(separator: ",") + "}"
            }
            let pad = String(repeating: "  ", count: indent + 1)
            let closePad = String(repeating: "  ", count: indent)
            return "{\n" + obj.entries.map { pad + JSONValue.escape($0.key) + ": " + $0.value.serialized(pretty: true, indent: indent + 1) }.joined(separator: ",\n") + "\n" + closePad + "}"
        }
    }

    public static func escape(_ s: String) -> String {
        var out = "\""
        for scalar in s.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
        return out
    }
}

// MARK: - Backup envelope

public struct BackupError: Error, LocalizedError, Equatable {
    public let message: String
    public var errorDescription: String? { message }
    public init(_ message: String) { self.message = message }
}

public struct BackupEnvelope: Equatable, Sendable {
    public var version: String
    public var exportedAt: String
    public var settings: JSONValue
    public var subjects: [JSONObject]
    public var roadmaps: [JSONObject]
    public var sessions: [JSONObject]
    public var schedules: [JSONObject]
    public var scheduleCompletions: [JSONObject]
    public var oneOffTasks: [JSONObject]
    public var calendarSources: [JSONObject]
    public var freezeEvents: [JSONObject]
    public var streakPolicyHistory: [JSONObject]
    public var customThemes: [JSONValue]?
    public var activeTheme: String?
}

public enum BackupValidator {
    public static let desktopBackupVersion = "studynexus-desktop-1.0"

    public static func parseAndValidate(_ rawJson: String) throws -> BackupEnvelope {
        let value: JSONValue
        do {
            value = try JSONValue.parse(rawJson)
        } catch {
            throw BackupError("This file isn't a StudyNexus file, or it's damaged.")
        }
        guard let root = value.objectValue else {
            throw BackupError("This file isn't a StudyNexus file, or it's damaged.")
        }
        let version = root["version"]?.stringValue ?? ""
        guard version == desktopBackupVersion else {
            throw BackupError("Unsupported backup version '\(version)'. Expected '\(desktopBackupVersion)'.")
        }
        let exportedAt = root["exportedAt"]?.stringValue ?? ""
        guard !exportedAt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BackupError("Backup exportedAt must not be blank.")
        }
        guard let settings = root["settings"] else {
            throw BackupError("This file isn't a StudyNexus file, or it's damaged.")
        }

        func objects(_ key: String) throws -> [JSONObject] {
            guard let v = root[key] else { return [] }
            if v.isNull { return [] }
            guard let arr = v.arrayValue else {
                throw BackupError("This file isn't a StudyNexus file, or it's damaged.")
            }
            return try arr.map { item in
                guard let obj = item.objectValue else {
                    throw BackupError("This file isn't a StudyNexus file, or it's damaged.")
                }
                return obj
            }
        }

        var themes: [JSONValue]?
        if let t = root["customThemes"], !t.isNull {
            guard let arr = t.arrayValue else { throw BackupError("This file isn't a StudyNexus file, or it's damaged.") }
            themes = arr
        }
        var activeTheme: String?
        if let a = root["activeTheme"], !a.isNull {
            guard let s = a.stringValue else { throw BackupError("This file isn't a StudyNexus file, or it's damaged.") }
            activeTheme = s
        }

        return BackupEnvelope(
            version: version,
            exportedAt: exportedAt,
            settings: settings,
            subjects: try objects("subjects"),
            roadmaps: try objects("roadmaps"),
            sessions: try objects("sessions"),
            schedules: try objects("schedules"),
            scheduleCompletions: try objects("scheduleCompletions"),
            oneOffTasks: try objects("oneOffTasks"),
            calendarSources: try objects("calendarSources"),
            freezeEvents: try objects("freezeEvents"),
            streakPolicyHistory: try objects("streakPolicyHistory"),
            customThemes: themes,
            activeTheme: activeTheme
        )
    }
}

/// Number of entities in a backup, for the compare dialog.
public struct BackupCounts: Equatable, Sendable {
    public var roadmaps: Int = 0
    public var topics: Int = 0
    public var sessions: Int = 0
    public var schedules: Int = 0
    public var oneOffTasks: Int = 0
    public var customThemes: Int = 0

    public init() {}

    public func format() -> String {
        let base = "\(roadmaps) roadmaps · \(topics) topics · \(sessions) sessions · \(schedules) schedules · \(oneOffTasks) tasks"
        return customThemes > 0 ? "\(base) · \(customThemes) themes" : base
    }

    public static func count(_ backup: BackupEnvelope) -> BackupCounts {
        var counts = BackupCounts()
        counts.roadmaps = backup.roadmaps.count
        counts.topics = backup.roadmaps.reduce(0) { sum, rm in
            let milestones = rm["milestones"]?.arrayValue ?? rm["days"]?.arrayValue ?? []
            return sum + milestones.reduce(0) { s, ms in s + (ms.objectValue?["topics"]?.arrayValue?.count ?? 0) }
        }
        counts.sessions = backup.sessions.count
        counts.schedules = backup.schedules.count
        counts.oneOffTasks = backup.oneOffTasks.count
        counts.customThemes = backup.customThemes?.count ?? 0
        return counts
    }
}
