import Foundation

public struct SmartSettleConfig: Sendable {
    public let quietWindowSeconds: TimeInterval
    public let reactCapSeconds: TimeInterval
    public let extraCapSeconds: TimeInterval
    public let pollIntervalSeconds: TimeInterval

    public init(
        quietWindowSeconds: TimeInterval = 0.25,
        reactCapSeconds: TimeInterval = 1.2,
        extraCapSeconds: TimeInterval = 0.9,
        pollIntervalSeconds: TimeInterval = 0.05
    ) {
        self.quietWindowSeconds = max(0.05, quietWindowSeconds)
        self.reactCapSeconds = max(0.1, reactCapSeconds)
        self.extraCapSeconds = max(0.1, extraCapSeconds)
        self.pollIntervalSeconds = max(0.01, pollIntervalSeconds)
    }
}

public struct SmartSettleObservation: Sendable {
    public let frameChangesCount: UInt64
    public let lastChangedAt: TimeInterval?
    public let spinnerActive: Bool
    public let axSignature: String
    public let axBusyIndicatorPresent: Bool
    public let now: TimeInterval

    public init(
        frameChangesCount: UInt64,
        lastChangedAt: TimeInterval?,
        spinnerActive: Bool,
        axSignature: String,
        axBusyIndicatorPresent: Bool,
        now: TimeInterval
    ) {
        self.frameChangesCount = frameChangesCount
        self.lastChangedAt = lastChangedAt
        self.spinnerActive = spinnerActive
        self.axSignature = axSignature
        self.axBusyIndicatorPresent = axBusyIndicatorPresent
        self.now = now
    }
}

public enum SmartSettleDecision: Equatable, Sendable {
    case wait(reason: String)
    case settled(reason: String, needsFreshFrame: Bool)
}

public enum SmartSettleOutcome: Equatable, Sendable {
    case settled(reason: String, needsFreshFrame: Bool, sawReaction: Bool)
    case cancelled
}

/// Deterministic settle engine inspired by FreeFall's `brain/settle.py` + PR #3409 + PR #3490.
/// Recognizes reactions from EITHER pixel changes (`FrameRing`) OR Accessibility table changes
/// (crucial for Background mode), filters idle quiet windows, waits on spinners/busy indicators,
/// ignores pre-action confirmation churn via explicit baseline, and enforces a hard upper bound.
public struct SmartSettleEvaluator: Sendable {
    public let config: SmartSettleConfig
    public let baselineFrameChanges: UInt64
    public let baselineAXSignature: String
    public let startedAt: TimeInterval

    public init(
        config: SmartSettleConfig = SmartSettleConfig(),
        baselineFrameChanges: UInt64,
        baselineAXSignature: String,
        startedAt: TimeInterval
    ) {
        self.config = config
        self.baselineFrameChanges = baselineFrameChanges
        self.baselineAXSignature = baselineAXSignature
        self.startedAt = startedAt
    }

    public func evaluate(_ obs: SmartSettleObservation) -> SmartSettleDecision {
        let elapsed = max(0, obs.now - startedAt)
        let pixelChanged = obs.frameChangesCount > baselineFrameChanges
        let axChanged = obs.axSignature != baselineAXSignature
        let sawReaction = pixelChanged || axChanged
        let hardCap = config.reactCapSeconds + config.extraCapSeconds

        if elapsed >= hardCap {
            return .settled(reason: sawReaction ? "hard_cap_after_reaction" : "hard_cap_timeout", needsFreshFrame: !pixelChanged)
        }

        if obs.axBusyIndicatorPresent {
            return .wait(reason: "ax_busy_indicator")
        }

        if obs.spinnerActive {
            return .wait(reason: "spinner_active")
        }

        if pixelChanged, let lastChangedAt = obs.lastChangedAt {
            let quietFor = max(0, obs.now - lastChangedAt)
            if quietFor < config.quietWindowSeconds {
                return .wait(reason: "screen_still_changing")
            }
            return .settled(reason: "pixel_quiet", needsFreshFrame: false)
        }

        if axChanged {
            if elapsed < min(0.18, config.quietWindowSeconds) {
                return .wait(reason: "ax_changed_settling")
            }
            return .settled(reason: "ax_changed", needsFreshFrame: false)
        }

        if elapsed < config.reactCapSeconds {
            return .wait(reason: "awaiting_reaction")
        }

        return .settled(reason: "no_reaction_timeout", needsFreshFrame: true)
    }

    public static func waitUntilSettled(
        evaluator: SmartSettleEvaluator,
        isCancelled: @Sendable () -> Bool,
        observe: @Sendable () -> SmartSettleObservation
    ) async -> SmartSettleOutcome {
        while !Task.isCancelled && !isCancelled() {
            let obs = observe()
            switch evaluator.evaluate(obs) {
            case .settled(let reason, let needsFreshFrame):
                let sawReaction = obs.frameChangesCount > evaluator.baselineFrameChanges
                    || obs.axSignature != evaluator.baselineAXSignature
                return .settled(reason: reason, needsFreshFrame: needsFreshFrame, sawReaction: sawReaction)
            case .wait:
                let ns = UInt64(max(0.01, evaluator.config.pollIntervalSeconds) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: ns)
            }
        }
        return .cancelled
    }
}
