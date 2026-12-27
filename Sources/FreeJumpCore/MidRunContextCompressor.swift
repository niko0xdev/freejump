import Foundation

/// Execution profile trading speed/tokens against deeper verification and visual grounding.
public enum AgentQualityMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case fast
    case quality

    public var id: Self { self }

    public var displayName: String {
        switch self {
        case .fast: return "Fast"
        case .quality: return "Quality"
        }
    }

    public var defaultMaxSteps: Int {
        switch self {
        case .fast: return 12
        case .quality: return 24
        }
    }

    public var defaultReasoningEffort: String {
        switch self {
        case .fast: return "low"
        case .quality: return "medium"
        }
    }

    public var disablesThinkingOnNormalStep: Bool {
        self == .fast
    }

    public var enablesSetOfMarkOCR: Bool {
        self == .quality
    }

    public var promptAddendum: String {
        switch self {
        case .fast:
            return "Mode: FAST — act decisively in minimal steps and finish promptly once verified."
        case .quality:
            return "Mode: QUALITY — verify every state change against fresh UI/vision output before advancing, and double-check all facts before finishing."
        }
    }
}

public protocol AgentQualityPreferences: AnyObject, Sendable {
    var mode: AgentQualityMode { get set }
}

public final class UserDefaultsAgentQualityPreferences: AgentQualityPreferences, @unchecked Sendable {
    public static let shared = UserDefaultsAgentQualityPreferences()
    public static let storageKey = "io.github.niko0xdev.freejump.agent-quality-mode"

    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var mode: AgentQualityMode {
        get {
            lock.lock()
            defer { lock.unlock() }
            guard let raw = defaults.string(forKey: Self.storageKey),
                  let parsed = AgentQualityMode(rawValue: raw) else {
                return .fast
            }
            return parsed
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            defaults.set(newValue.rawValue, forKey: Self.storageKey)
        }
    }
}

/// Live context window usage snapshot surfaced to the UI memory ring.
public struct ContextUsageSnapshot: Equatable, Sendable {
    public let estimatedTokens: Int
    public let budgetTokens: Int
    public let compressionCount: Int
    public let isCompressing: Bool

    public init(
        estimatedTokens: Int,
        budgetTokens: Int,
        compressionCount: Int = 0,
        isCompressing: Bool = false
    ) {
        self.estimatedTokens = max(0, estimatedTokens)
        self.budgetTokens = max(1, budgetTokens)
        self.compressionCount = max(0, compressionCount)
        self.isCompressing = isCompressing
    }

    public var fraction: Double {
        min(1.0, Double(estimatedTokens) / Double(budgetTokens))
    }
}

/// Request asking the human to complete an interactive step (sign-in, 2FA, CAPTCHA, permission dialog)
/// and resume the agent with one click on the non-activating `HumanHandoffBar`.
public struct HandoffRequest: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let reason: String
    public let appName: String?
    public let fromAgentScreen: Bool

    public init(
        id: UUID = UUID(),
        reason: String,
        appName: String? = nil,
        fromAgentScreen: Bool = false
    ) {
        self.id = id
        self.reason = ElementTextHygiene.clean(reason, maxLength: 200)
        self.appName = appName.map { ElementTextHygiene.clean($0, maxLength: 80) }
        self.fromAgentScreen = fromAgentScreen
    }
}

/// Mid-run context compressor inspired by AutoCua's `CompressionController`.
/// Monitors live token usage, triggers when crossing `thresholdTokens`, enforces a
/// generation counter so stale async summaries never splice, and respects a re-arm step gap
/// so it cannot thrash.
public actor MidRunContextCompressor {
    public let thresholdTokens: Int
    public let budgetTokens: Int
    public let rearmStepGap: Int
    public let keepTailMessages: Int

    private var activeGeneration: UInt64 = 0
    private var lastCompressedStep: Int?
    private var compressionCount: Int = 0
    private var isCompressing: Bool = false

    public init(
        thresholdTokens: Int = 80_000,
        budgetTokens: Int = 110_000,
        rearmStepGap: Int = 4,
        keepTailMessages: Int = 6
    ) {
        self.thresholdTokens = max(500, thresholdTokens)
        self.budgetTokens = max(self.thresholdTokens, budgetTokens)
        self.rearmStepGap = max(1, rearmStepGap)
        self.keepTailMessages = max(2, keepTailMessages)
    }

    public func reset(generation: UInt64) {
        activeGeneration = generation
        lastCompressedStep = nil
        compressionCount = 0
        isCompressing = false
    }

    public func estimateTokens(
        messages: [FastGUIMessage],
        reportedInputTokens: Int? = nil
    ) -> Int {
        let charCount = messages.reduce(0) { sum, msg in
            let imageEstimate = msg.imageBase64JPEG != nil ? 1200 * 4 : 0
            return sum + msg.text.count + imageEstimate
        }
        let heuristic = max(1, charCount / 4)
        if let reportedInputTokens, reportedInputTokens > 0 {
            return max(reportedInputTokens, heuristic)
        }
        return heuristic
    }

    public func snapshot(
        messages: [FastGUIMessage],
        reportedInputTokens: Int? = nil
    ) -> ContextUsageSnapshot {
        ContextUsageSnapshot(
            estimatedTokens: estimateTokens(messages: messages, reportedInputTokens: reportedInputTokens),
            budgetTokens: budgetTokens,
            compressionCount: compressionCount,
            isCompressing: isCompressing
        )
    }

    /// Splices a `<handoff_summary>` into `history` in place when usage crosses `thresholdTokens`.
    /// Preserves the first user message and the most recent `keepTailMessages` messages verbatim.
    /// Returns `true` if compression was applied.
    public func compactInPlaceIfNeeded(
        history: inout [FastGUIMessage],
        generation: UInt64,
        currentStep: Int,
        plan: AgentTaskPlan,
        scratchpad: [String],
        reportedInputTokens: Int? = nil,
        summarizer: (@Sendable (String) async -> String?)? = nil
    ) async -> Bool {
        guard generation == activeGeneration else { return false }
        let estimated = estimateTokens(messages: history, reportedInputTokens: reportedInputTokens)
        guard estimated >= thresholdTokens else { return false }
        if let last = lastCompressedStep, (currentStep - last) < rearmStepGap {
            return false
        }
        guard history.count > keepTailMessages + 2 else { return false }

        let head = history[0]
        let tailStart = history.count - keepTailMessages
        let middle = Array(history[1..<tailStart])
        let tail = Array(history[tailStart...])

        let dump = Self.buildDump(middle: middle, plan: plan, scratchpad: scratchpad)
        isCompressing = true
        let llmSummary = await summarizer?(dump)
        isCompressing = false

        // Reject stale results if a new turn or stop bumped the generation counter while awaiting.
        guard generation == activeGeneration else { return false }

        let body: String
        if let llmSummary, !llmSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            body = SecretRedactor.redactPatterns(llmSummary.trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            body = Self.deterministicFallbackSummary(middle: middle, plan: plan, scratchpad: scratchpad)
        }

        let handoffText = "<handoff_summary compression=\"\(compressionCount + 1)\">\n\(body)\n</handoff_summary>"
        let handoffMsg = FastGUIMessage(role: "assistant", text: handoffText)
        let ackMsg = FastGUIMessage(role: "user", text: "Continue from the handoff summary above without re-doing completed steps.")

        history = [head, handoffMsg, ackMsg] + tail
        lastCompressedStep = currentStep
        compressionCount += 1
        return true
    }

    private static func buildDump(
        middle: [FastGUIMessage],
        plan: AgentTaskPlan,
        scratchpad: [String]
    ) -> String {
        var sections: [String] = []
        if plan.hasPlan {
            sections.append(plan.promptSummary())
        }
        if !scratchpad.isEmpty {
            sections.append("Scratchpad:\n" + scratchpad.suffix(12).map { "- \($0)" }.joined(separator: "\n"))
        }
        let transcript = middle.map { msg in
            let snippet = msg.text.count > 600 ? String(msg.text.prefix(600)) + "…" : msg.text
            return "[\(msg.role.uppercased())] \(snippet)"
        }.joined(separator: "\n")
        sections.append("Earlier steps:\n\(transcript)")
        return sections.joined(separator: "\n\n")
    }

    private static func deterministicFallbackSummary(
        middle: [FastGUIMessage],
        plan: AgentTaskPlan,
        scratchpad: [String]
    ) -> String {
        var lines: [String] = []
        if plan.hasPlan {
            lines.append(plan.promptSummary())
        }
        if !scratchpad.isEmpty {
            lines.append("Key notes:")
            for note in scratchpad.suffix(10) {
                lines.append("- \(SecretRedactor.redactPatterns(ElementTextHygiene.clean(note, maxLength: 180)))")
            }
        }
        let highlights = middle
            .filter { $0.role == "assistant" }
            .suffix(6)
            .map { SecretRedactor.redactPatterns(ElementTextHygiene.clean($0.text, maxLength: 180)) }
            .filter { !$0.isEmpty }
        if !highlights.isEmpty {
            lines.append("Recent actions summarized:")
            for h in highlights {
                lines.append("- \(h)")
            }
        }
        return lines.isEmpty ? "Earlier conversation steps compacted to stay within context budget." : lines.joined(separator: "\n")
    }
}
