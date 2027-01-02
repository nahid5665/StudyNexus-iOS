import Foundation
import Observation

/// Device-only preferences (not part of backups). Mirrors Android `LocalPrefs` + iOS-only extras.
@Observable
final class LocalPrefs {
    private let defaults: UserDefaults

    var showStreakAndFreezes: Bool { didSet { defaults.set(showStreakAndFreezes, forKey: Keys.showStreak) } }
    var chimeEnabled: Bool { didSet { defaults.set(chimeEnabled, forKey: Keys.chime) } }
    var vibrateEnabled: Bool { didSet { defaults.set(vibrateEnabled, forKey: Keys.vibrate) } }
    var dailyReminderEnabled: Bool { didSet { defaults.set(dailyReminderEnabled, forKey: Keys.dailyReminderOn) } }
    var dailyReminderTime: String { didSet { defaults.set(dailyReminderTime, forKey: Keys.dailyReminderTime) } }
    var classReminderMins: Int { didSet { defaults.set(classReminderMins, forKey: Keys.classReminderMins) } }
    var taskRemindersEnabled: Bool { didSet { defaults.set(taskRemindersEnabled, forKey: Keys.taskRemindersOn) } }
    var autoBackupDriveMode: String { didSet { defaults.set(autoBackupDriveMode, forKey: Keys.driveAutoMode) } }
    var localBackupFolderBookmark: Data? { didSet { defaults.set(localBackupFolderBookmark, forKey: Keys.localFolderBookmark) } }
    var localBackupFolderName: String? { didSet { defaults.set(localBackupFolderName, forKey: Keys.localFolderName) } }
    var localBackupAuto: Bool { didSet { defaults.set(localBackupAuto, forKey: Keys.localAuto) } }
    var updateNotificationsEnabled: Bool { didSet { defaults.set(updateNotificationsEnabled, forKey: Keys.updateNotifications) } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.showStreakAndFreezes = defaults.object(forKey: Keys.showStreak) as? Bool ?? true
        self.chimeEnabled = defaults.object(forKey: Keys.chime) as? Bool ?? true
        self.vibrateEnabled = defaults.object(forKey: Keys.vibrate) as? Bool ?? true
        self.dailyReminderEnabled = defaults.object(forKey: Keys.dailyReminderOn) as? Bool ?? false
        self.dailyReminderTime = defaults.string(forKey: Keys.dailyReminderTime) ?? "20:00"
        self.classReminderMins = defaults.object(forKey: Keys.classReminderMins) as? Int ?? 10
        self.taskRemindersEnabled = defaults.object(forKey: Keys.taskRemindersOn) as? Bool ?? true
        self.autoBackupDriveMode = defaults.string(forKey: Keys.driveAutoMode) ?? "off"
        self.localBackupFolderBookmark = defaults.data(forKey: Keys.localFolderBookmark)
        self.localBackupFolderName = defaults.string(forKey: Keys.localFolderName)
        self.localBackupAuto = defaults.object(forKey: Keys.localAuto) as? Bool ?? false
        self.updateNotificationsEnabled = defaults.object(forKey: Keys.updateNotifications) as? Bool ?? true
    }

    // MARK: Counters and stamps

    func getLastAutoDriveBackupDate() -> String? { defaults.string(forKey: Keys.lastDriveAutoDate) }
    func setLastAutoDriveBackupDate(_ date: String) { defaults.set(date, forKey: Keys.lastDriveAutoDate) }

    func getLocalDataRevision() -> Int64 { defaults.object(forKey: Keys.localDataRev) as? Int64 ?? 0 }
    @discardableResult
    func bumpLocalDataRevision() -> Int64 {
        let next = getLocalDataRevision() + 1
        defaults.set(next, forKey: Keys.localDataRev)
        return next
    }
    func getLastUploadedRevision() -> Int64 { defaults.object(forKey: Keys.lastUploadedRev) as? Int64 ?? 0 }
    func setLastUploadedRevision(_ rev: Int64) { defaults.set(rev, forKey: Keys.lastUploadedRev) }

    func getLastIcsRefreshMs() -> Int64 { defaults.object(forKey: Keys.lastIcsRefreshMs) as? Int64 ?? 0 }
    func setLastIcsRefreshMs(_ ms: Int64) { defaults.set(ms, forKey: Keys.lastIcsRefreshMs) }

    // MARK: Reminders

    func getFiredReminderKeys() -> Set<String> { Set(defaults.stringArray(forKey: Keys.firedReminders) ?? []) }

    func markReminderFired(_ key: String, dateStr: String) {
        let parsed = LocalDate(dateStr) ?? LocalDate.today(in: TimeZone.current)
        let oldest = parsed.plusDays(-1).description
        var updated = getFiredReminderKeys().filter { String($0.prefix(while: { $0 != "|" })) >= oldest }
        updated.insert(key)
        defaults.set(Array(updated), forKey: Keys.firedReminders)
    }

    func getScheduledReminderIds() -> Set<String> { Set(defaults.stringArray(forKey: Keys.scheduledReminderIds) ?? []) }
    func setScheduledReminderIds(_ ids: Set<String>) { defaults.set(Array(ids), forKey: Keys.scheduledReminderIds) }

    // MARK: Updates

    func getLastNotifiedUpdate() -> String? { defaults.string(forKey: Keys.lastNotifiedUpdate) }
    func setLastNotifiedUpdate(_ tag: String?) { defaults.set(tag, forKey: Keys.lastNotifiedUpdate) }
    func getLastUpdateCheckMs() -> Int64 { defaults.object(forKey: Keys.lastUpdateCheckMs) as? Int64 ?? 0 }
    func setLastUpdateCheckMs(_ ms: Int64) { defaults.set(ms, forKey: Keys.lastUpdateCheckMs) }

    // MARK: Notification permission bookkeeping

    func wasNotificationPermissionAsked() -> Bool { defaults.bool(forKey: Keys.notificationAsked) }
    func markNotificationPermissionAsked() { defaults.set(true, forKey: Keys.notificationAsked) }

    // MARK: Cleared finished routines (per local day)

    func getClearedRoutines(_ day: String) -> Set<String> {
        let stored = defaults.stringArray(forKey: Keys.clearedRoutines) ?? []
        let prefix = day + " "
        return Set(stored.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) })
    }

    func setClearedRoutines(_ day: String, _ keys: Set<String>) {
        defaults.set(keys.map { "\(day) \($0)" }, forKey: Keys.clearedRoutines)
    }

    // MARK: Daily reminder content bookkeeping

    func getDailyReminderDate() -> String? { defaults.string(forKey: Keys.dailyReminderDate) }
    func setDailyReminderDate(_ value: String?) { defaults.set(value, forKey: Keys.dailyReminderDate) }

    // MARK: Timer phase notification id

    func getTimerPhaseNotificationIds() -> [String] { defaults.stringArray(forKey: Keys.timerPhaseIds) ?? [] }
    func setTimerPhaseNotificationIds(_ ids: [String]) { defaults.set(ids, forKey: Keys.timerPhaseIds) }

    private enum Keys {
        static let showStreak = "show_streak_and_freezes"
        static let chime = "chime_enabled"
        static let vibrate = "vibrate_enabled"
        static let dailyReminderOn = "daily_reminder_enabled"
        static let dailyReminderTime = "daily_reminder_time"
        static let classReminderMins = "class_reminder_mins"
        static let taskRemindersOn = "task_reminders_enabled"
        static let driveAutoMode = "auto_backup_drive_mode"
        static let lastDriveAutoDate = "last_drive_auto_date"
        static let localFolderBookmark = "local_backup_folder_bookmark"
        static let localFolderName = "local_backup_folder_name"
        static let localAuto = "local_backup_auto"
        static let updateNotifications = "update_notifications_enabled"
        static let lastNotifiedUpdate = "last_notified_update"
        static let lastUpdateCheckMs = "last_update_check_ms"
        static let localDataRev = "local_data_revision"
        static let lastUploadedRev = "last_uploaded_revision"
        static let lastIcsRefreshMs = "last_ics_refresh_ms"
        static let notificationAsked = "notification_permission_asked"
        static let clearedRoutines = "cleared_routines"
        static let firedReminders = "fired_reminder_keys"
        static let scheduledReminderIds = "scheduled_reminder_ids"
        static let dailyReminderDate = "daily_reminder_date"
        static let timerPhaseIds = "timer_phase_notification_ids"
    }
}
