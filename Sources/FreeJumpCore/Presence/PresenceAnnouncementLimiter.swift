import Foundation

/// Rate limits and deduplicates VoiceOver announcements so fast agent runs never flood speech output.
public final class PresenceAnnouncementLimiter: @unchecked Sendable {
    private let lock = NSLock()
    private let nowProvider: () -> Date
    private let minIntervalSeconds: TimeInterval
    private let dedupeWindowSeconds: TimeInterval

    private var lastAnnouncedAt: Date?
    private var recentMessages: [String: Date] = [:]

    public init(
        minIntervalSeconds: TimeInterval = 1.2,
        dedupeWindowSeconds: TimeInterval = 3.0,
        nowProvider: @escaping () -> Date = { Date() }
    ) {
        self.minIntervalSeconds = max(0, minIntervalSeconds)
        self.dedupeWindowSeconds = max(0, dedupeWindowSeconds)
        self.nowProvider = nowProvider
    }

    public func shouldAnnounce(message: String, phase: AgentPresencePhase) -> Bool {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        lock.lock()
        defer { lock.unlock() }

        let now = nowProvider()
        recentMessages = recentMessages.filter { now.timeIntervalSince($0.value) < dedupeWindowSeconds }

        let isCritical: Bool
        switch phase {
        case .awaitingApproval, .done, .failed:
            isCritical = true
        case .thinking, .looking, .acting:
            isCritical = false
        }

        // Deduplicate identical messages inside the dedupe window.
        if recentMessages[trimmed] != nil {
            if phase != .awaitingApproval && phase != .failed {
                return false
            }
        }

        // Rate limit non-critical phases.
        if !isCritical, let lastAt = lastAnnouncedAt,
           now.timeIntervalSince(lastAt) < minIntervalSeconds {
            return false
        }

        lastAnnouncedAt = now
        recentMessages[trimmed] = now
        return true
    }

    public func reset() {
        lock.lock()
        lastAnnouncedAt = nil
        recentMessages.removeAll()
        lock.unlock()
    }
}
