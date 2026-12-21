import AppKit
import Foundation
import FreeJumpCore

/// Posts concise, rate-limited, sanitised Accessibility announcements for VoiceOver users.
final class PresenceVoiceOverAnnouncer: AgentPresenceSink, @unchecked Sendable {
    static let shared = PresenceVoiceOverAnnouncer()

    private let preferences: AgentPresencePreferences
    private let limiter: PresenceAnnouncementLimiter
    private let lock = NSLock()
    private var fence = AgentPresenceGenerationFence()

    init(
        preferences: AgentPresencePreferences = .shared,
        limiter: PresenceAnnouncementLimiter = PresenceAnnouncementLimiter()
    ) {
        self.preferences = preferences
        self.limiter = limiter
    }

    func emit(_ event: AgentPresenceEvent) {
        guard preferences.voiceOverAnnouncementsEnabled else { return }

        let accepted: Bool = lock.withLock {
            fence.shouldAccept(event)
        }
        guard accepted else { return }

        let message = Self.formatAnnouncement(for: event)
        guard limiter.shouldAnnounce(message: message, phase: event.phase) else { return }

        let priority: NSAccessibilityPriorityLevel
        switch event.phase {
        case .awaitingApproval, .failed:
            priority = .high
        case .done:
            priority = .medium
        case .thinking, .looking, .acting:
            priority = .low
        }

        DispatchQueue.main.async {
            NSAccessibility.post(
                element: NSApp as Any,
                notification: .announcementRequested,
                userInfo: [
                    .announcement: message,
                    .priority: priority.rawValue
                ]
            )
        }
    }

    static func formatAnnouncement(for event: AgentPresenceEvent) -> String {
        let safeLabel = PresenceLabelSanitiser.sanitizeRaw(event.label)
        guard !safeLabel.isEmpty else { return "" }
        switch event.phase {
        case .awaitingApproval:
            return Localizer.format("presence.vo.approval", safeLabel)
        case .acting:
            return Localizer.format("presence.vo.acting", safeLabel)
        case .looking:
            return Localizer.format("presence.vo.looking", safeLabel)
        case .thinking:
            return Localizer.format("presence.vo.thinking", safeLabel)
        case .done:
            return Localizer.format("presence.vo.done", safeLabel)
        case .failed:
            return Localizer.format("presence.vo.failed", safeLabel)
        }
    }
}
