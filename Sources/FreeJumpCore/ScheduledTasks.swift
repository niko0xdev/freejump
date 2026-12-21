import CoreGraphics
import Foundation

public struct RecurringTaskSchedule: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var prompt: String
    /// ISO weekday numbers: 1 = Sunday, 2 = Monday, ..., 7 = Saturday (matches Calendar.component(.weekday)).
    public var weekdays: Set<Int>
    public var hour: Int
    public var minute: Int
    public var targetApps: [String]
    public var isEnabled: Bool
    public var approvedAt: Date?
    public var lastFiredDayKey: String?

    public init(
        id: UUID = UUID(),
        name: String,
        prompt: String,
        weekdays: Set<Int> = [2, 3, 4, 5, 6],
        hour: Int = 8,
        minute: Int = 30,
        targetApps: [String] = [],
        isEnabled: Bool = true,
        approvedAt: Date? = nil,
        lastFiredDayKey: String? = nil
    ) {
        self.id = id
        self.name = name
        self.prompt = prompt
        self.weekdays = weekdays.filter { (1...7).contains($0) }
        self.hour = max(0, min(23, hour))
        self.minute = max(0, min(59, minute))
        self.targetApps = targetApps
        self.isEnabled = isEnabled
        self.approvedAt = approvedAt
        self.lastFiredDayKey = lastFiredDayKey
    }

    public static let allowedResourceClasses: Set<ToolResourceClass> = [.compute, .backgroundRead]

    public func isDue(at now: Date, calendar: Calendar = .current) -> Bool {
        guard isEnabled, approvedAt != nil else { return false }
        let comps = calendar.dateComponents([.year, .month, .day, .weekday, .hour, .minute], from: now)
        guard let weekday = comps.weekday, weekdays.contains(weekday),
              let curHour = comps.hour, let curMin = comps.minute,
              let y = comps.year, let m = comps.month, let d = comps.day else {
            return false
        }
        let dayKey = String(format: "%04d-%02d-%02d", y, m, d)
        guard lastFiredDayKey != dayKey else { return false }
        let nowMinutes = curHour * 60 + curMin
        let targetMinutes = hour * 60 + minute
        // Allow catch-up if Mac woke up later the same day after the scheduled minute.
        return nowMinutes >= targetMinutes
    }

    public func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

public enum ScheduledRunOutcome: String, Codable, Equatable, Sendable {
    case completed
    case skippedLockedOrAsleep = "skipped_locked_or_asleep"
    case skippedPaused = "skipped_paused"
    case skippedUnapproved = "skipped_unapproved"
    case refusedNonReadOnly = "refused_non_read_only"
    case failed
}

/// Content-free audit entry for every scheduled run.
public struct ScheduledRunAuditEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let scheduleID: UUID
    public let scheduleName: String
    public let startedAt: Date
    public let endedAt: Date
    public let outcome: ScheduledRunOutcome
    public let note: String?

    public init(
        id: UUID = UUID(),
        scheduleID: UUID,
        scheduleName: String,
        startedAt: Date,
        endedAt: Date,
        outcome: ScheduledRunOutcome,
        note: String? = nil
    ) {
        self.id = id
        self.scheduleID = scheduleID
        self.scheduleName = scheduleName
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.outcome = outcome
        self.note = note
    }
}

public protocol ScheduleClock: Sendable {
    func now() -> Date
    func calendar() -> Calendar
}

public struct SystemScheduleClock: ScheduleClock {
    public init() {}
    public func now() -> Date { Date() }
    public func calendar() -> Calendar { .current }
}

public protocol SystemAwakeProvider: Sendable {
    func isScreenUnlockedAndAwake() -> Bool
}

public struct LiveSystemAwakeProvider: SystemAwakeProvider {
    public init() {}
    public func isScreenUnlockedAndAwake() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else {
            return true
        }
        if let locked = dict["CGSSessionScreenIsLocked"] as? Bool, locked {
            return false
        }
        if let onConsole = dict["kCGSSessionOnConsoleKey"] as? Bool, !onConsole {
            return false
        }
        return true
    }
}

public struct ScheduledTaskStoreSnapshot: Codable, Equatable, Sendable {
    public var globalPaused: Bool
    public var schedules: [RecurringTaskSchedule]
    public var auditLog: [ScheduledRunAuditEntry]

    public init(
        globalPaused: Bool = false,
        schedules: [RecurringTaskSchedule] = [],
        auditLog: [ScheduledRunAuditEntry] = []
    ) {
        self.globalPaused = globalPaused
        self.schedules = schedules
        self.auditLog = auditLog
    }
}

/// Manages recurring read-only scheduled tasks (e.g. a weekday morning brief).
/// - Strict read-only enforcement: only `.compute` and `.backgroundRead` tools are allowed.
/// - Per-schedule approval at creation; any edit clears `approvedAt` and requires re-approval.
/// - Global pause switch halts every schedule immediately.
/// - Locked/asleep Mac records a clean `skippedLockedOrAsleep` audit entry, never a failure.
public actor RecurringTaskScheduler {
    public static let shared = RecurringTaskScheduler()
    public static let maxAuditEntries = 100

    public typealias TaskRunner = @Sendable (RecurringTaskSchedule, Set<ToolResourceClass>) async -> ScheduledRunOutcome

    private let fileURL: URL
    private let clock: any ScheduleClock
    private let awakeProvider: any SystemAwakeProvider
    private var state: ScheduledTaskStoreSnapshot
    private var isTicking = false

    public init(
        fileURL: URL? = nil,
        clock: any ScheduleClock = SystemScheduleClock(),
        awakeProvider: any SystemAwakeProvider = LiveSystemAwakeProvider()
    ) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let baseDir: URL = {
                if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
                    return appSupport.appendingPathComponent("FreeJump", isDirectory: true)
                }
                return URL(fileURLWithPath: NSHomeDirectory())
                    .appendingPathComponent("Library/Application Support/FreeJump", isDirectory: true)
            }()
            self.fileURL = baseDir.appendingPathComponent("schedules.json")
        }
        self.clock = clock
        self.awakeProvider = awakeProvider
        if let data = try? Data(contentsOf: self.fileURL),
           let decoded = try? JSONDecoder().decode(ScheduledTaskStoreSnapshot.self, from: data) {
            self.state = decoded
        } else {
            self.state = ScheduledTaskStoreSnapshot()
        }
    }

    public func snapshot() -> ScheduledTaskStoreSnapshot {
        state
    }

    public func setGlobalPaused(_ paused: Bool) {
        state.globalPaused = paused
        persist()
    }

    @discardableResult
    public func upsertSchedule(_ schedule: RecurringTaskSchedule, approveNow: Bool) -> RecurringTaskSchedule {
        var next = schedule
        if let idx = state.schedules.firstIndex(where: { $0.id == schedule.id }) {
            let existing = state.schedules[idx]
            let contentChanged = existing.prompt != schedule.prompt
                || existing.weekdays != schedule.weekdays
                || existing.hour != schedule.hour
                || existing.minute != schedule.minute
                || existing.targetApps != schedule.targetApps
            if contentChanged && !approveNow {
                // Any edit requires explicit re-approval before firing again.
                next.approvedAt = nil
            } else if approveNow {
                next.approvedAt = clock.now()
            } else {
                next.approvedAt = existing.approvedAt
            }
            state.schedules[idx] = next
        } else {
            next.approvedAt = approveNow ? clock.now() : nil
            state.schedules.append(next)
        }
        persist()
        return next
    }

    public func deleteSchedule(id: UUID) {
        state.schedules.removeAll { $0.id == id }
        persist()
    }

    /// Evaluates every schedule against the current clock and runs due read-only tasks.
    @discardableResult
    public func tick(runner: TaskRunner) async -> [ScheduledRunAuditEntry] {
        guard !isTicking else { return [] }
        isTicking = true
        defer { isTicking = false }

        let now = clock.now()
        let cal = clock.calendar()
        var emitted: [ScheduledRunAuditEntry] = []

        for idx in state.schedules.indices {
            var sched = state.schedules[idx]
            guard sched.isEnabled else { continue }

            if state.globalPaused {
                continue
            }
            guard sched.approvedAt != nil else {
                continue
            }
            guard sched.isDue(at: now, calendar: cal) else {
                continue
            }

            let start = clock.now()
            let day = sched.dayKey(for: now, calendar: cal)
            if !awakeProvider.isScreenUnlockedAndAwake() {
                sched.lastFiredDayKey = day
                state.schedules[idx] = sched
                let entry = ScheduledRunAuditEntry(
                    scheduleID: sched.id,
                    scheduleName: sched.name,
                    startedAt: start,
                    endedAt: clock.now(),
                    outcome: .skippedLockedOrAsleep,
                    note: "Skipped because the Mac screen is locked or asleep."
                )
                appendAudit(entry)
                emitted.append(entry)
                continue
            }

            sched.lastFiredDayKey = day
            state.schedules[idx] = sched
            persist()

            let outcome = await runner(sched, RecurringTaskSchedule.allowedResourceClasses)
            let entry = ScheduledRunAuditEntry(
                scheduleID: sched.id,
                scheduleName: sched.name,
                startedAt: start,
                endedAt: clock.now(),
                outcome: outcome,
                note: outcome == .refusedNonReadOnly ? "Write or foreground tool refused for scheduled task." : nil
            )
            appendAudit(entry)
            emitted.append(entry)
        }
        persist()
        return emitted
    }

    /// Checks whether a tool name is permitted inside a scheduled read-only run.
    public static func isToolAllowed(_ tool: MacToolName) -> Bool {
        RecurringTaskSchedule.allowedResourceClasses.contains(tool.resourceClass)
    }

    private func appendAudit(_ entry: ScheduledRunAuditEntry) {
        state.auditLog.insert(entry, at: 0)
        if state.auditLog.count > Self.maxAuditEntries {
            state.auditLog = Array(state.auditLog.prefix(Self.maxAuditEntries))
        }
    }

    private func persist() {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
