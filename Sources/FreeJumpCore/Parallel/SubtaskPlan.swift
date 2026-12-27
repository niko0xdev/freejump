import Foundation

public enum SubtaskFailurePolicy: String, Codable, Equatable, Sendable {
    case partialResults = "partial_results"
    case abortAll = "abort_all"
}

public enum SubtaskBackendHint: String, Codable, Equatable, Sendable {
    case fastGUI = "fast_gui"
    case claudeCode = "claude_code"
    case codex
    case openCode = "opencode"
    case pi
    case auto
}

public struct SubtaskSpec: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let instruction: String
    public let resourceClass: ToolResourceClass
    public let assignedApps: [String]
    public let assignedWindowRef: String?
    public let dependencies: [String]
    public let maxSteps: Int
    public let timeoutSeconds: TimeInterval
    public let maxTokens: Int?
    public let backendHint: SubtaskBackendHint

    public init(
        id: String,
        title: String,
        instruction: String,
        resourceClass: ToolResourceClass,
        assignedApps: [String] = [],
        assignedWindowRef: String? = nil,
        dependencies: [String] = [],
        maxSteps: Int = 4,
        timeoutSeconds: TimeInterval = 30,
        maxTokens: Int? = nil,
        backendHint: SubtaskBackendHint = .fastGUI
    ) {
        self.id = id
        self.title = title
        self.instruction = instruction
        self.resourceClass = resourceClass
        self.assignedApps = assignedApps
        self.assignedWindowRef = assignedWindowRef
        self.dependencies = dependencies
        self.maxSteps = maxSteps
        self.timeoutSeconds = timeoutSeconds
        self.maxTokens = maxTokens
        self.backendHint = backendHint
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        instruction = try c.decode(String.self, forKey: .instruction)
        resourceClass = try c.decode(ToolResourceClass.self, forKey: .resourceClass)
        assignedApps = try c.decodeIfPresent([String].self, forKey: .assignedApps) ?? []
        assignedWindowRef = try c.decodeIfPresent(String.self, forKey: .assignedWindowRef)
        dependencies = try c.decodeIfPresent([String].self, forKey: .dependencies) ?? []
        maxSteps = try c.decodeIfPresent(Int.self, forKey: .maxSteps) ?? 4
        timeoutSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .timeoutSeconds) ?? 30
        maxTokens = try c.decodeIfPresent(Int.self, forKey: .maxTokens)
        backendHint = try c.decodeIfPresent(SubtaskBackendHint.self, forKey: .backendHint) ?? .fastGUI
    }

    public var isReadOnly: Bool {
        resourceClass == .compute || resourceClass == .backgroundRead
    }

    public var allowedToolClasses: Set<ToolResourceClass> {
        switch resourceClass {
        case .compute:
            return [.compute]
        case .backgroundRead:
            return [.compute, .backgroundRead]
        case .backgroundWrite:
            return [.compute, .backgroundRead, .backgroundWrite]
        case .foreground:
            return Set(ToolResourceClass.allCases)
        }
    }
}

public struct SubtaskPlan: Codable, Equatable, Sendable {
    public let planID: String
    public let subtasks: [SubtaskSpec]
    public let failurePolicy: SubtaskFailurePolicy
    public let maxParallelWorkers: Int?

    public init(
        planID: String = "plan_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased(),
        subtasks: [SubtaskSpec],
        failurePolicy: SubtaskFailurePolicy = .partialResults,
        maxParallelWorkers: Int? = nil
    ) {
        self.planID = planID
        self.subtasks = subtasks
        self.failurePolicy = failurePolicy
        self.maxParallelWorkers = maxParallelWorkers
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        planID = try c.decodeIfPresent(String.self, forKey: .planID)
            ?? "plan_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
        subtasks = try c.decode([SubtaskSpec].self, forKey: .subtasks)
        failurePolicy = try c.decodeIfPresent(SubtaskFailurePolicy.self, forKey: .failurePolicy) ?? .partialResults
        maxParallelWorkers = try c.decodeIfPresent(Int.self, forKey: .maxParallelWorkers)
    }

    public var isReadOnly: Bool {
        subtasks.allSatisfy(\.isReadOnly)
    }

    /// Write or foreground plans ALWAYS require explicit user approval regardless of auto-run settings.
    public func requiresUserApproval(autoRunReadOnlyEnabled: Bool) -> Bool {
        if !isReadOnly { return true }
        return !autoRunReadOnlyEnabled
    }

    /// Mode-aware approval check: read-only plans respect `autoRunReadOnlyEnabled`;
    /// write/foreground plans auto-run only when the parent session is in `.auto` mode.
    public func requiresUserApproval(
        autoRunReadOnlyEnabled: Bool,
        parentPermissionMode: PermissionMode
    ) -> Bool {
        if isReadOnly { return !autoRunReadOnlyEnabled }
        if parentPermissionMode == .auto { return false }
        return true
    }
}

public enum ParallelPlanDispatchOutcome: Equatable, Sendable {
    case completed(SynthesisOutput)
    case awaitingApproval(planID: String, subtaskCount: Int)
    case disabled
    case failed(String)
}

public enum SubtaskPlanValidationError: String, Error, Equatable, Sendable {
    case invalidJSON = "invalid_plan_json"
    case emptyPlan = "empty_plan"
    case tooManySubtasks = "too_many_subtasks"
    case duplicateSubtaskID = "duplicate_subtask_id"
    case invalidSubtaskID = "invalid_subtask_id"
    case emptyTitleOrInstruction = "empty_title_or_instruction"
    case instructionTooLong = "instruction_too_long"
    case missingDependency = "missing_dependency"
    case dependencyCycle = "dependency_cycle"
    case blockedApp = "blocked_app"
    case permissionModeExceeded = "permission_mode_exceeded"
    case invalidResourceClassMismatch = "invalid_resource_class_mismatch"
    case invalidAssignedWindow = "invalid_assigned_window"
}

public enum SubtaskPlanValidator {
    public static let maxSubtasks = 6
    public static let maxInstructionLength = 500
    public static let maxTitleLength = 80

    public static func parseAndValidate(
        json: String,
        parentPermissionMode: PermissionMode = .ask,
        maxWorkers: Int = 4
    ) throws -> SubtaskPlan {
        guard let data = json.data(using: .utf8) else {
            throw SubtaskPlanValidationError.invalidJSON
        }
        let decoded: SubtaskPlan
        do {
            decoded = try JSONDecoder().decode(SubtaskPlan.self, from: data)
        } catch {
            throw SubtaskPlanValidationError.invalidJSON
        }
        return try validate(decoded, parentPermissionMode: parentPermissionMode, maxWorkers: maxWorkers)
    }

    public static func validate(
        _ plan: SubtaskPlan,
        parentPermissionMode: PermissionMode = .ask,
        maxWorkers: Int = 4
    ) throws -> SubtaskPlan {
        guard !plan.subtasks.isEmpty else {
            throw SubtaskPlanValidationError.emptyPlan
        }
        guard plan.subtasks.count <= maxSubtasks else {
            throw SubtaskPlanValidationError.tooManySubtasks
        }

        var seenIDs: Set<String> = []
        var sanitizedSubtasks: [SubtaskSpec] = []

        for sub in plan.subtasks {
            let trimmedID = sub.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedID.isEmpty, trimmedID.count <= 48,
                  trimmedID.range(of: "^[a-zA-Z0-9_-]+$", options: .regularExpression) != nil else {
                throw SubtaskPlanValidationError.invalidSubtaskID
            }
            guard seenIDs.insert(trimmedID).inserted else {
                throw SubtaskPlanValidationError.duplicateSubtaskID
            }

            let cleanTitle = ElementTextHygiene.clean(sub.title, maxLength: maxTitleLength)
            let cleanInstruction = ElementTextHygiene.clean(sub.instruction, maxLength: maxInstructionLength + 10)
            guard !cleanTitle.isEmpty, !cleanInstruction.isEmpty else {
                throw SubtaskPlanValidationError.emptyTitleOrInstruction
            }
            guard cleanInstruction.count <= maxInstructionLength else {
                throw SubtaskPlanValidationError.instructionTooLong
            }

            // Never grant more authority than the parent's permission mode.
            if parentPermissionMode == .readOnly && !sub.isReadOnly {
                throw SubtaskPlanValidationError.permissionModeExceeded
            }

            // Reject blocked password managers and auth UI agents unconditionally.
            var cleanedApps: [String] = []
            for app in sub.assignedApps {
                let cleanApp = ElementTextHygiene.clean(app, maxLength: 80)
                if cleanApp.isEmpty { continue }
                if WindowScopeManager.isBlockedApp(bundleIdentifier: cleanApp, appName: cleanApp) {
                    throw SubtaskPlanValidationError.blockedApp
                }
                cleanedApps.append(cleanApp)
            }

            // Class consistency: foreground/backgroundRead/backgroundWrite expect target app or window scope
            // when the instruction names explicit apps, and compute subtasks must not claim exclusive apps to write.
            if sub.resourceClass == .compute && !cleanedApps.isEmpty {
                throw SubtaskPlanValidationError.invalidResourceClassMismatch
            }

            if let ref = sub.assignedWindowRef {
                guard sub.resourceClass != .compute, cleanedApps.count == 1,
                      ref.range(of: #"^win_[a-zA-Z0-9_-]{8,64}$"#, options: .regularExpression) != nil else {
                    throw SubtaskPlanValidationError.invalidAssignedWindow
                }
            }

            sanitizedSubtasks.append(SubtaskSpec(
                id: trimmedID,
                title: cleanTitle,
                instruction: cleanInstruction,
                resourceClass: sub.resourceClass,
                assignedApps: cleanedApps,
                assignedWindowRef: sub.assignedWindowRef,
                dependencies: sub.dependencies.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) },
                maxSteps: max(1, min(sub.maxSteps, 10)),
                timeoutSeconds: max(1, min(sub.timeoutSeconds, 120)),
                maxTokens: sub.maxTokens.map { max(100, min($0, 32000)) },
                backendHint: sub.backendHint
            ))
        }

        // Verify all dependency IDs exist.
        for sub in sanitizedSubtasks {
            for dep in sub.dependencies {
                guard seenIDs.contains(dep) else {
                    throw SubtaskPlanValidationError.missingDependency
                }
                if dep == sub.id {
                    throw SubtaskPlanValidationError.dependencyCycle
                }
            }
        }

        // Kahn's algorithm cycle check.
        _ = try topologicalOrder(subtasks: sanitizedSubtasks)

        let cappedWorkers = plan.maxParallelWorkers.map { max(1, min($0, min(maxWorkers, 4))) }
        return SubtaskPlan(
            planID: plan.planID,
            subtasks: sanitizedSubtasks,
            failurePolicy: plan.failurePolicy,
            maxParallelWorkers: cappedWorkers
        )
    }

    public static func topologicalOrder(subtasks: [SubtaskSpec]) throws -> [SubtaskSpec] {
        var inDegree: [String: Int] = [:]
        var dependents: [String: [String]] = [:]
        var byID: [String: SubtaskSpec] = [:]
        for sub in subtasks {
            byID[sub.id] = sub
            inDegree[sub.id] = sub.dependencies.count
            for dep in sub.dependencies {
                dependents[dep, default: []].append(sub.id)
            }
        }
        var queue = subtasks.map(\.id).filter { (inDegree[$0] ?? 0) == 0 }.sorted()
        var ordered: [SubtaskSpec] = []
        while !queue.isEmpty {
            let current = queue.removeFirst()
            if let spec = byID[current] {
                ordered.append(spec)
            }
            for next in (dependents[current] ?? []).sorted() {
                let d = (inDegree[next] ?? 1) - 1
                inDegree[next] = d
                if d == 0 {
                    queue.append(next)
                    queue.sort()
                }
            }
        }
        guard ordered.count == subtasks.count else {
            throw SubtaskPlanValidationError.dependencyCycle
        }
        return ordered
    }
}
