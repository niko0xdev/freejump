import Foundation

public enum RecordedActionKind: String, Codable, Equatable, Sendable {
    case press
    case setValue = "set_value"
    case shortcut
    case openApp = "open_app"
    case navigate
}

public struct RecordedWorkflowStep: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let appName: String
    public let bundleID: String?
    public let actionKind: RecordedActionKind
    public let targetRole: String
    public var targetLabel: String
    public var parameterName: String?
    public let timestampOffsetMs: Int

    public init(
        id: UUID = UUID(),
        appName: String,
        bundleID: String? = nil,
        actionKind: RecordedActionKind,
        targetRole: String,
        targetLabel: String,
        parameterName: String? = nil,
        timestampOffsetMs: Int = 0
    ) {
        self.id = id
        self.appName = appName
        self.bundleID = bundleID
        self.actionKind = actionKind
        self.targetRole = targetRole
        self.targetLabel = targetLabel
        self.parameterName = parameterName
        self.timestampOffsetMs = max(0, timestampOffsetMs)
    }
}

/// Captures semantic AX milestones during "Show Me Once" recording mode.
///
/// Security invariants:
/// - Never records inside `AXSecureTextField` or blocked password-manager/auth apps.
/// - Never stores raw typed text or secrets; text input steps are auto-parameterized (`{{input_1}}`).
/// - Sanitises every label through `PresenceLabelSanitiser` + `SecretRedactor`.
public actor WorkflowRecorder {
    public static let shared = WorkflowRecorder()
    public static let maxSteps = 25

    public private(set) var isRecording = false
    public private(set) var steps: [RecordedWorkflowStep] = []
    private var startedAt: Date?
    private var inputCounter = 0

    public init() {}

    public func start() {
        steps = []
        inputCounter = 0
        startedAt = Date()
        isRecording = true
    }

    public func stop() -> [RecordedWorkflowStep] {
        isRecording = false
        startedAt = nil
        return steps
    }

    @discardableResult
    public func record(
        appName: String,
        bundleID: String? = nil,
        actionKind: RecordedActionKind,
        targetRole: String,
        targetLabel: String,
        isSecureField: Bool = false,
        rawTextInput: String? = nil
    ) -> RecordedWorkflowStep? {
        guard isRecording else { return nil }
        guard steps.count < Self.maxSteps else { return nil }
        if isSecureField || targetRole == "AXSecureTextField" { return nil }
        if AppTrustPolicyStore.shared.isBlocked(bundleIdentifier: bundleID, appName: appName) { return nil }

        let safeLabel = ElementTextHygiene.clean(SecretRedactor.redactPatterns(targetLabel))
        let paramName: String?
        if actionKind == .setValue || rawTextInput != nil {
            inputCounter += 1
            paramName = "{{input_\(inputCounter)}}"
        } else {
            paramName = nil
        }

        let offsetMs = startedAt.map { Int(Date().timeIntervalSince($0) * 1000) } ?? 0
        let step = RecordedWorkflowStep(
            appName: appName,
            bundleID: bundleID,
            actionKind: actionKind,
            targetRole: targetRole,
            targetLabel: String(safeLabel.prefix(64)),
            parameterName: paramName,
            timestampOffsetMs: offsetMs
        )
        steps.append(step)
        return step
    }
}

public enum WorkflowToSkillPackConverter {
    /// Converts recorded semantic steps into a validated, data-only `AppSkillPack`.
    public static func convert(name: String, steps: [RecordedWorkflowStep]) -> AppSkillPack {
        let primaryStep = steps.first
        let appName = primaryStep?.appName ?? "Custom"
        let bundleIDs = Array(Set(steps.compactMap(\.bundleID))).sorted()
        let slug = name.lowercased()
            .replacingOccurrences(of: "[^a-z0-9-]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let safeID = slug.isEmpty ? "workflow-\(Int(Date().timeIntervalSince1970))" : String(slug.prefix(40))

        var shortcuts: [String] = []
        var playbookLines: [String] = ["Workflow: \(ElementTextHygiene.clean(name).prefix(48))."]

        for (idx, step) in steps.prefix(8).enumerated() {
            switch step.actionKind {
            case .shortcut:
                let candidate = step.targetLabel.lowercased()
                if candidate.hasPrefix("cmd+") && shortcuts.count < 8 {
                    shortcuts.append(String(candidate.prefix(60)))
                }
                playbookLines.append("\(idx + 1). Use shortcut \(step.targetLabel).")
            case .press:
                playbookLines.append("\(idx + 1). Click '\(step.targetLabel)' in \(step.appName).")
            case .setValue:
                let token = step.parameterName ?? "{{input}}"
                playbookLines.append("\(idx + 1). Enter \(token) in '\(step.targetLabel)'.")
            case .openApp:
                playbookLines.append("\(idx + 1). Open \(step.appName).")
            case .navigate:
                playbookLines.append("\(idx + 1). Navigate to \(step.parameterName ?? "{{url}}").")
            }
        }

        let playbook = String(playbookLines.joined(separator: " ").prefix(580))
        return AppSkillPack(
            schemaVersion: 1,
            id: safeID,
            appName: appName,
            bundleIdentifiers: Array(bundleIDs.prefix(5)),
            aliases: [safeID],
            shortcuts: shortcuts,
            playbook: playbook,
            overrideBuiltIn: false,
            author: "recorded"
        )
    }

    public static func buildReplayPrompt(pack: AppSkillPack, parameters: [String: String]) -> String {
        var expanded = pack.playbook
        for (key, value) in parameters {
            let safe = SecretRedactor.redactPatterns(ElementTextHygiene.clean(value))
            let token = key.hasPrefix("{{") ? key : "{{\(key)}}"
            expanded = expanded.replacingOccurrences(of: token, with: safe)
        }
        return "Follow this semantic workflow adaptively (re-read UI elements before clicking):\n\(expanded)"
    }
}
