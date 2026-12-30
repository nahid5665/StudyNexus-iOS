import Foundation

public enum TimerMode: String, CaseIterable, Codable, Sendable {
    case focus
    case pomodoro
    case continuous
}

public enum TimerPhase: String, Sendable {
    case idle
    case focus
    case breakTime
}

public struct TimerConfig: Equatable, Sendable {
    public var mode: TimerMode
    public var focusDurationSecs: Int
    public var breakDurationSecs: Int
    public var autoStartNextPomodoro: Bool

    public init(mode: TimerMode = .focus, focusDurationSecs: Int = 25 * 60, breakDurationSecs: Int = 5 * 60, autoStartNextPomodoro: Bool = false) {
        self.mode = mode
        self.focusDurationSecs = focusDurationSecs
        self.breakDurationSecs = breakDurationSecs
        self.autoStartNextPomodoro = autoStartNextPomodoro
    }
}

public struct SessionLengths: Equatable, Sendable {
    public var focusSecs: Int
    public var breakSecs: Int
    public init(focusSecs: Int, breakSecs: Int) {
        self.focusSecs = focusSecs
        self.breakSecs = breakSecs
    }
}

public struct SessionSummary: Equatable, Sendable {
    public var mode: TimerMode
    public var loggedMinutes: Int
    public var interruptions: Int
    public init(mode: TimerMode, loggedMinutes: Int, interruptions: Int) {
        self.mode = mode
        self.loggedMinutes = loggedMinutes
        self.interruptions = interruptions
    }
}

public struct TimerState: Equatable, Sendable {
    public var config: TimerConfig
    public var phase: TimerPhase
    public var isRunning: Bool
    public var phaseTargetSecs: Int
    public var phaseElapsedMs: Int64
    public var sessionFocusMs: Int64
    public var interruptions: Int
    public var lastStartedAtMs: Int64?
    /// The usual (Settings) lengths while `config` holds different ones for this session only.
    public var usualLengths: SessionLengths?

    public init(config: TimerConfig = TimerConfig(), phase: TimerPhase = .idle, isRunning: Bool = false, phaseTargetSecs: Int? = nil, phaseElapsedMs: Int64 = 0, sessionFocusMs: Int64 = 0, interruptions: Int = 0, lastStartedAtMs: Int64? = nil, usualLengths: SessionLengths? = nil) {
        self.config = config
        self.phase = phase
        self.isRunning = isRunning
        self.phaseTargetSecs = phaseTargetSecs ?? config.focusDurationSecs
        self.phaseElapsedMs = phaseElapsedMs
        self.sessionFocusMs = sessionFocusMs
        self.interruptions = interruptions
        self.lastStartedAtMs = lastStartedAtMs
        self.usualLengths = usualLengths
    }

    public var remainingSecs: Int {
        switch config.mode {
        case .continuous:
            return Int(phaseElapsedMs / 1000)
        default:
            return max(0, phaseTargetSecs - Int(phaseElapsedMs / 1000))
        }
    }
}

public struct TimerAdvanceResult: Sendable {
    public var state: TimerState
    public var completedSession: SessionSummary?
    public var phaseChime: TimerPhase?

    public init(state: TimerState, completedSession: SessionSummary? = nil, phaseChime: TimerPhase? = nil) {
        self.state = state
        self.completedSession = completedSession
        self.phaseChime = phaseChime
    }
}

public enum TimerEngine {
    /// Rounds elapsed seconds to whole minutes (half up); nil under one minute.
    public static func durationSecondsToMinutes(_ seconds: Int64) -> Int? {
        if seconds < 60 { return nil }
        let minutes = Int((Double(seconds) / 60.0).rounded())
        return max(1, minutes)
    }

    public static func start(_ state: TimerState, nowMs: Int64) -> TimerState {
        if state.isRunning { return state }
        let nextPhase: TimerPhase = state.phase == .idle ? .focus : state.phase
        var target = state.phaseTargetSecs
        if state.phase == .idle && state.config.mode == .continuous { target = 0 }
        var next = state
        next.phase = nextPhase
        next.isRunning = true
        next.phaseTargetSecs = target
        next.lastStartedAtMs = nowMs
        return next
    }

    public static func pause(_ state: TimerState, nowMs: Int64) -> TimerAdvanceResult {
        if !state.isRunning { return TimerAdvanceResult(state: state) }
        let advanced = advance(state, nowMs: nowMs)
        let countInterruption = advanced.state.isRunning && advanced.state.phase == .focus
        var next = advanced.state
        next.isRunning = false
        next.lastStartedAtMs = nil
        if countInterruption { next.interruptions += 1 }
        return TimerAdvanceResult(state: next, completedSession: advanced.completedSession, phaseChime: advanced.phaseChime)
    }

    public static func advance(_ state: TimerState, nowMs: Int64) -> TimerAdvanceResult {
        if !state.isRunning { return TimerAdvanceResult(state: state) }
        guard let startedAt = state.lastStartedAtMs else { return TimerAdvanceResult(state: state) }
        let deltaMs = max(0, nowMs - startedAt)

        if state.config.mode == .continuous {
            var next = state
            next.phaseElapsedMs += deltaMs
            next.sessionFocusMs += deltaMs
            next.lastStartedAtMs = nowMs
            return TimerAdvanceResult(state: next)
        }

        let targetMs = Int64(state.phaseTargetSecs) * 1000
        let totalPhaseMs = state.phaseElapsedMs + deltaMs
        if totalPhaseMs < targetMs {
            var next = state
            next.phaseElapsedMs = totalPhaseMs
            if state.phase == .focus { next.sessionFocusMs += deltaMs }
            next.lastStartedAtMs = nowMs
            return TimerAdvanceResult(state: next)
        }

        switch state.phase {
        case .focus:
            let remainingToTargetMs = max(0, targetMs - state.phaseElapsedMs)
            let totalFocusMs = state.sessionFocusMs + remainingToTargetMs
            if state.config.mode == .focus {
                let logged = durationSecondsToMinutes(totalFocusMs / 1000)
                let summary = logged.map { SessionSummary(mode: .focus, loggedMinutes: $0, interruptions: state.interruptions) }
                return TimerAdvanceResult(state: reset(state), completedSession: summary, phaseChime: .focus)
            } else {
                var next = state
                next.phase = .breakTime
                next.isRunning = true
                next.phaseTargetSecs = state.config.breakDurationSecs
                next.phaseElapsedMs = 0
                next.sessionFocusMs = totalFocusMs
                next.lastStartedAtMs = nowMs
                return TimerAdvanceResult(state: next, completedSession: nil, phaseChime: .focus)
            }
        case .breakTime:
            var next = state
            next.phase = .focus
            next.phaseTargetSecs = state.config.focusDurationSecs
            next.phaseElapsedMs = 0
            if state.config.autoStartNextPomodoro {
                next.isRunning = true
                next.lastStartedAtMs = nowMs
            } else {
                next.isRunning = false
                next.lastStartedAtMs = nil
            }
            return TimerAdvanceResult(state: next, completedSession: nil, phaseChime: .breakTime)
        case .idle:
            return TimerAdvanceResult(state: state)
        }
    }

    public static func stopAndLog(_ state: TimerState, nowMs: Int64) -> TimerAdvanceResult {
        let advanced = state.isRunning ? advance(state, nowMs: nowMs) : TimerAdvanceResult(state: state)
        let totalFocusSecs = advanced.state.sessionFocusMs / 1000
        let logged = durationSecondsToMinutes(totalFocusSecs)
        let summary = logged.map { SessionSummary(mode: state.config.mode, loggedMinutes: $0, interruptions: advanced.state.interruptions) }
        return TimerAdvanceResult(state: reset(state), completedSession: summary, phaseChime: nil)
    }

    public static func addMinutes(_ state: TimerState, minutes: Int) -> TimerState {
        if state.config.mode == .continuous { return state }
        var next = state
        next.phaseTargetSecs = min(max(state.phaseTargetSecs + minutes * 60, 60), 28_800)
        return next
    }

    public static func reset(_ config: TimerConfig) -> TimerState {
        TimerState(config: config)
    }

    public static func reset(_ state: TimerState) -> TimerState {
        guard let usual = state.usualLengths else { return reset(state.config) }
        var config = state.config
        config.focusDurationSecs = usual.focusSecs
        config.breakDurationSecs = usual.breakSecs
        return reset(config)
    }

    public static func setSessionLengths(_ state: TimerState, _ lengths: SessionLengths) -> TimerState {
        if state.phase != .idle || state.config.mode == .continuous { return state }
        let current = SessionLengths(focusSecs: state.config.focusDurationSecs, breakSecs: state.config.breakDurationSecs)
        let usual = state.usualLengths ?? current
        var next = state
        next.config.focusDurationSecs = lengths.focusSecs
        next.config.breakDurationSecs = lengths.breakSecs
        next.phaseTargetSecs = lengths.focusSecs
        next.usualLengths = usual == lengths ? nil : usual
        return next
    }

    public static func setUsualLengths(_ state: TimerState, _ lengths: SessionLengths) -> TimerState {
        let idle = state.phase == .idle
        let usual = state.usualLengths
        if let usual = usual, (!idle || usual == lengths) {
            var next = state
            next.usualLengths = lengths
            return next
        }
        let focusChanged = state.config.focusDurationSecs != lengths.focusSecs
        var next = state
        next.config.focusDurationSecs = lengths.focusSecs
        next.config.breakDurationSecs = lengths.breakSecs
        next.usualLengths = nil
        if idle && focusChanged { next.phaseTargetSecs = lengths.focusSecs }
        return next
    }
}
