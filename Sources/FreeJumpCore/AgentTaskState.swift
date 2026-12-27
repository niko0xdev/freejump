import Foundation

public enum AgentTaskStepStatus: String, Codable, Equatable, Sendable {
    case pending
    case inProgress = "in_progress"
    case done
    case skipped

    public var marker: String {
        switch self {
        case .done: return "[x]"
        case .inProgress: return "[>]"
        case .pending: return "[ ]"
        case .skipped: return "[-]"
        }
    }
}

public struct AgentTaskStep: Codable, Equatable, Identifiable, Sendable {
    public var id: Int { index }
    public let index: Int
    public let title: String
    public var status: AgentTaskStepStatus

    public init(index: Int, title: String, status: AgentTaskStepStatus = .pending) {
        self.index = index
        self.title = title
        self.status = status
    }
}

/// Lightweight checklist state maintained per turn by `FastGUIBackend` so the agent
/// plans multi-step goals, tracks progress across steps, and avoids finishing prematurely.
public struct AgentTaskPlan: Equatable, Sendable {
    public let goal: String
    public private(set) var steps: [AgentTaskStep]

    public init(goal: String, steps: [AgentTaskStep] = []) {
        self.goal = goal
        self.steps = steps
    }

    public var hasPlan: Bool {
        !steps.isEmpty
    }

    public var hasIncompleteSteps: Bool {
        steps.contains { $0.status == .pending || $0.status == .inProgress }
    }

    public var completedCount: Int {
        steps.filter { $0.status == .done || $0.status == .skipped }.count
    }

    public var incompleteStepDescriptions: [String] {
        steps
            .filter { $0.status == .pending || $0.status == .inProgress }
            .map { "#\($0.index) \($0.title)" }
    }

    public var currentActiveStep: AgentTaskStep? {
        steps.first(where: { $0.status == .inProgress })
            ?? steps.first(where: { $0.status == .pending })
    }

    public mutating func setSteps(_ rawSteps: [String]) {
        let cleaned = rawSteps
            .map { ElementTextHygiene.clean($0, maxLength: 140) }
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return }
        let capped = cleaned.prefix(12)
        self.steps = capped.enumerated().map { offset, title in
            AgentTaskStep(
                index: offset + 1,
                title: title,
                status: offset == 0 ? .inProgress : .pending
            )
        }
    }

    @discardableResult
    public mutating func markStepDone(index: Int) -> AgentTaskStep? {
        guard let pos = steps.firstIndex(where: { $0.index == index }) else {
            return nil
        }
        steps[pos].status = .done
        advanceActiveStep()
        return steps[pos]
    }

    @discardableResult
    public mutating func markStepDone(matching text: String) -> AgentTaskStep? {
        let trimmed = ElementTextHygiene.clean(text, maxLength: 140).lowercased()
        if trimmed.isEmpty {
            if let activePos = steps.firstIndex(where: { $0.status == .inProgress })
                ?? steps.firstIndex(where: { $0.status == .pending }) {
                steps[activePos].status = .done
                advanceActiveStep()
                return steps[activePos]
            }
            return nil
        }
        if let matchPos = steps.firstIndex(where: {
            ($0.status == .inProgress || $0.status == .pending)
                && $0.title.lowercased().contains(trimmed)
        }) {
            steps[matchPos].status = .done
            advanceActiveStep()
            return steps[matchPos]
        }
        if let reverseMatchPos = steps.firstIndex(where: {
            ($0.status == .inProgress || $0.status == .pending)
                && trimmed.contains($0.title.lowercased())
        }) {
            steps[reverseMatchPos].status = .done
            advanceActiveStep()
            return steps[reverseMatchPos]
        }
        return nil
    }

    private mutating func advanceActiveStep() {
        guard !steps.contains(where: { $0.status == .inProgress }) else { return }
        if let nextPos = steps.firstIndex(where: { $0.status == .pending }) {
            steps[nextPos].status = .inProgress
        }
    }

    public func promptSummary() -> String {
        guard !steps.isEmpty else { return "" }
        let lines = steps.map { "\($0.status.marker) \($0.index). \($0.title)" }
        return "Current plan (\(completedCount)/\(steps.count) done):\n" + lines.joined(separator: "\n")
    }

    public func humanStatusLine() -> String? {
        guard let active = currentActiveStep else { return nil }
        return "Step \(active.index)/\(steps.count): \(active.title)"
    }
}

/// Compacts finished turns into concise `(user, assistant)` pairs so multi-turn follow-ups
/// retain goals, actions, facts, and questions without carrying stale AX dumps or old `#N` IDs.
public enum AgentTurnMemoryCompactor {
    public static func compactTurn(
        prompt: String,
        actions: [String],
        notes: [String],
        outcome: String,
        wasQuestion: Bool
    ) -> [FastGUIMessage] {
        let cleanPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let boundedPrompt = cleanPrompt.count > 600
            ? String(cleanPrompt.prefix(600)) + "…"
            : cleanPrompt

        var summaryParts: [String] = []
        let compactActions = actions
            .compactMap { raw -> String? in
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, trimmed.lowercased() != "done." else { return nil }
                if let firstLine = trimmed.split(whereSeparator: \.isNewline).first {
                    var line = String(firstLine).trimmingCharacters(in: .whitespacesAndNewlines)
                    if line.contains("<untrusted_web_result") {
                        line = line.replacingOccurrences(of: #"<untrusted_web_result[^>]*>"#, with: "web_search result", options: .regularExpression)
                    }
                    return line.count > 70 ? String(line.prefix(70)) + "…" : line
                }
                return nil
            }
        if !compactActions.isEmpty {
            let tail = compactActions.suffix(6).joined(separator: "; ")
            summaryParts.append("Actions taken: \(tail)")
        }
        let compactNotes = notes
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !compactNotes.isEmpty {
            let tail = compactNotes.suffix(6).joined(separator: "; ")
            summaryParts.append("Notes: \(tail)")
        }
        let cleanOutcome = outcome.trimmingCharacters(in: .whitespacesAndNewlines)
        let boundedOutcome = cleanOutcome.count > 1400
            ? String(cleanOutcome.prefix(1400)) + "…"
            : cleanOutcome
        if wasQuestion {
            summaryParts.append("Asked user: \(boundedOutcome)")
        } else if !boundedOutcome.isEmpty {
            summaryParts.append("Result: \(boundedOutcome)")
        }

        let assistantSummary = summaryParts.isEmpty
            ? "done \"Completed.\""
            : summaryParts.joined(separator: "\n")

        return [
            FastGUIMessage(role: "user", text: "Previous request: \(boundedPrompt)"),
            FastGUIMessage(role: "assistant", text: assistantSummary)
        ]
    }

    /// Ensures strict `user → assistant` alternation ending on an `assistant` turn
    /// so restored or multi-turn histories never trigger HTTP 400 role errors.
    public static func sanitizeAlternatingHistory(_ messages: [FastGUIMessage]) -> [FastGUIMessage] {
        var cleaned: [FastGUIMessage] = []
        for msg in messages {
            let text = msg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let role = (msg.role == "assistant") ? "assistant" : "user"
            if cleaned.isEmpty {
                if role == "user" {
                    cleaned.append(FastGUIMessage(role: "user", text: text))
                }
                continue
            }
            if cleaned[cleaned.count - 1].role == role {
                cleaned[cleaned.count - 1] = FastGUIMessage(
                    role: role,
                    text: cleaned[cleaned.count - 1].text + "\n" + text
                )
            } else {
                cleaned.append(FastGUIMessage(role: role, text: text))
            }
        }
        while let last = cleaned.last, last.role == "user" {
            cleaned.removeLast()
        }
        return cleaned
    }

    public static func trimHistory(_ messages: [FastGUIMessage], maxMessages: Int = 24) -> [FastGUIMessage] {
        guard maxMessages > 0, messages.count > maxMessages else { return messages }
        var startIndex = messages.count - maxMessages
        // Keep history aligned on a user-message boundary whenever possible.
        if startIndex < messages.count, messages[startIndex].role != "user" {
            startIndex += 1
        }
        guard startIndex < messages.count else { return [] }
        return Array(messages[startIndex...])
    }
}
