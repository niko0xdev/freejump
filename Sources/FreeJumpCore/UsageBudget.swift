import Foundation

public struct ModelPriceEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: String { modelPattern.lowercased() }
    public var modelPattern: String
    public var inputUSDPerMillion: Double
    public var outputUSDPerMillion: Double

    public init(modelPattern: String, inputUSDPerMillion: Double, outputUSDPerMillion: Double) {
        self.modelPattern = modelPattern
        self.inputUSDPerMillion = max(0, inputUSDPerMillion)
        self.outputUSDPerMillion = max(0, outputUSDPerMillion)
    }
}

public struct UsageBudgetConfig: Codable, Equatable, Sendable {
    public var maxModelRequests: Int
    public var maxSteps: Int
    public var maxCostUSD: Double?
    public var warningThresholdPercent: Int
    public var persistHistory: Bool
    public var priceTable: [ModelPriceEntry]

    public init(
        maxModelRequests: Int = 0,
        maxSteps: Int = 0,
        maxCostUSD: Double? = nil,
        warningThresholdPercent: Int = 50,
        persistHistory: Bool = false,
        priceTable: [ModelPriceEntry] = UsageBudgetConfig.defaultPriceTable
    ) {
        self.maxModelRequests = max(0, maxModelRequests)
        self.maxSteps = max(0, maxSteps)
        self.maxCostUSD = maxCostUSD.flatMap { $0 > 0 ? $0 : nil }
        self.warningThresholdPercent = max(10, min(warningThresholdPercent, 95))
        self.persistHistory = persistHistory
        self.priceTable = priceTable
    }

    public static let defaultPriceTable: [ModelPriceEntry] = [
        ModelPriceEntry(modelPattern: "claude-opus", inputUSDPerMillion: 15.0, outputUSDPerMillion: 75.0),
        ModelPriceEntry(modelPattern: "claude-sonnet", inputUSDPerMillion: 3.0, outputUSDPerMillion: 15.0),
        ModelPriceEntry(modelPattern: "claude-haiku", inputUSDPerMillion: 0.80, outputUSDPerMillion: 4.0),
        ModelPriceEntry(modelPattern: "gpt-4o-mini", inputUSDPerMillion: 0.15, outputUSDPerMillion: 0.60),
        ModelPriceEntry(modelPattern: "gpt-4o", inputUSDPerMillion: 2.50, outputUSDPerMillion: 10.0)
    ]

    public func estimatedCostUSD(model: String, inputTokens: Int, outputTokens: Int) -> Double? {
        let lower = model.lowercased()
        guard let entry = priceTable.first(where: { !$0.modelPattern.isEmpty && lower.contains($0.modelPattern.lowercased()) }) else {
            return nil
        }
        let inCost = (Double(inputTokens) / 1_000_000.0) * entry.inputUSDPerMillion
        let outCost = (Double(outputTokens) / 1_000_000.0) * entry.outputUSDPerMillion
        return inCost + outCost
    }
}

public struct TaskUsageSnapshot: Equatable, Sendable {
    public var taskInputTokens: Int
    public var taskOutputTokens: Int
    public var taskModelRequests: Int
    public var taskSteps: Int
    public var taskEstimatedCostUSD: Double?
    public var sessionInputTokens: Int
    public var sessionOutputTokens: Int
    public var sessionModelRequests: Int
    public var sessionSteps: Int
    public var sessionEstimatedCostUSD: Double?
    public var activeWarning: String?

    public init(
        taskInputTokens: Int = 0,
        taskOutputTokens: Int = 0,
        taskModelRequests: Int = 0,
        taskSteps: Int = 0,
        taskEstimatedCostUSD: Double? = nil,
        sessionInputTokens: Int = 0,
        sessionOutputTokens: Int = 0,
        sessionModelRequests: Int = 0,
        sessionSteps: Int = 0,
        sessionEstimatedCostUSD: Double? = nil,
        activeWarning: String? = nil
    ) {
        self.taskInputTokens = taskInputTokens
        self.taskOutputTokens = taskOutputTokens
        self.taskModelRequests = taskModelRequests
        self.taskSteps = taskSteps
        self.taskEstimatedCostUSD = taskEstimatedCostUSD
        self.sessionInputTokens = sessionInputTokens
        self.sessionOutputTokens = sessionOutputTokens
        self.sessionModelRequests = sessionModelRequests
        self.sessionSteps = sessionSteps
        self.sessionEstimatedCostUSD = sessionEstimatedCostUSD
        self.activeWarning = activeWarning
    }

    public static let zero = TaskUsageSnapshot()
}

public struct UsageBudgetPause: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let reason: String
    public let snapshot: TaskUsageSnapshot

    public init(id: UUID = UUID(), reason: String, snapshot: TaskUsageSnapshot) {
        self.id = id
        self.reason = reason
        self.snapshot = snapshot
    }
}

public protocol UsageBudgetPreferences: AnyObject, Sendable {
    var config: UsageBudgetConfig { get set }
}

public final class UserDefaultsUsageBudgetPreferences: UsageBudgetPreferences, @unchecked Sendable {
    public static let shared = UserDefaultsUsageBudgetPreferences()
    public static let storageKey = "freejump.usageBudgetConfig"

    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var config: UsageBudgetConfig {
        get {
            lock.lock()
            defer { lock.unlock() }
            guard let data = defaults.data(forKey: Self.storageKey),
                  let decoded = try? JSONDecoder().decode(UsageBudgetConfig.self, from: data) else {
                return UsageBudgetConfig()
            }
            return decoded
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Self.storageKey)
            }
        }
    }
}

/// Tracks token usage, model requests, steps, and optional cost caps per task and per session.
/// Emits a non-blocking warning once per threshold crossing and pauses once when a limit is hit.
/// Nothing leaves the Mac or persists across launches unless the user opts in.
public actor UsageTracker {
    private var configProvider: @Sendable () -> UsageBudgetConfig
    private var currentModel = ""
    private var taskInput = 0
    private var taskOutput = 0
    private var taskRequests = 0
    private var taskSteps = 0
    private var taskCost: Double?
    private var sessionInput = 0
    private var sessionOutput = 0
    private var sessionRequests = 0
    private var sessionSteps = 0
    private var sessionCost: Double?
    private var warnedReasons: Set<String> = []
    private var pauseReportedForTask = false
    private var extraRequestsGranted = 0
    private var extraStepsGranted = 0
    private var extraCostGranted: Double = 0
    private var activeWarning: String?

    public init(configProvider: @escaping @Sendable () -> UsageBudgetConfig = { UserDefaultsUsageBudgetPreferences.shared.config }) {
        self.configProvider = configProvider
    }

    public func resetSession() {
        sessionInput = 0
        sessionOutput = 0
        sessionRequests = 0
        sessionSteps = 0
        sessionCost = nil
        beginTask(model: currentModel)
    }

    public func beginTask(model: String) {
        currentModel = model
        taskInput = 0
        taskOutput = 0
        taskRequests = 0
        taskSteps = 0
        taskCost = nil
        warnedReasons.removeAll()
        pauseReportedForTask = false
        extraRequestsGranted = 0
        extraStepsGranted = 0
        extraCostGranted = 0
        activeWarning = nil
    }

    @discardableResult
    public func recordUsage(_ event: UsageEvent, model: String? = nil) -> UsageBudgetPause? {
        if let model, !model.isEmpty { currentModel = model }
        let inTok = max(0, event.inputTokens ?? 0)
        let outTok = max(0, event.outputTokens ?? 0)
        taskInput += inTok
        taskOutput += outTok
        sessionInput += inTok
        sessionOutput += outTok
        taskRequests += 1
        sessionRequests += 1

        let cfg = configProvider()
        if let deltaCost = cfg.estimatedCostUSD(model: currentModel, inputTokens: inTok, outputTokens: outTok) {
            taskCost = (taskCost ?? 0) + deltaCost
            sessionCost = (sessionCost ?? 0) + deltaCost
        }
        return evaluateLimits(config: cfg)
    }

    @discardableResult
    public func recordStep() -> UsageBudgetPause? {
        taskSteps += 1
        sessionSteps += 1
        return evaluateLimits(config: configProvider())
    }

    public func allowContinuation() {
        let cfg = configProvider()
        if cfg.maxModelRequests > 0 {
            extraRequestsGranted = max(0, taskRequests - cfg.maxModelRequests) + cfg.maxModelRequests
        }
        if cfg.maxSteps > 0 {
            extraStepsGranted = max(0, taskSteps - cfg.maxSteps) + cfg.maxSteps
        }
        if let cap = cfg.maxCostUSD, cap > 0, let cost = taskCost {
            extraCostGranted = max(0, cost - cap) + cap
        }
        pauseReportedForTask = false
        activeWarning = nil
    }

    public func snapshot() -> TaskUsageSnapshot {
        TaskUsageSnapshot(
            taskInputTokens: taskInput,
            taskOutputTokens: taskOutput,
            taskModelRequests: taskRequests,
            taskSteps: taskSteps,
            taskEstimatedCostUSD: taskCost,
            sessionInputTokens: sessionInput,
            sessionOutputTokens: sessionOutput,
            sessionModelRequests: sessionRequests,
            sessionSteps: sessionSteps,
            sessionEstimatedCostUSD: sessionCost,
            activeWarning: activeWarning
        )
    }

    private func evaluateLimits(config cfg: UsageBudgetConfig) -> UsageBudgetPause? {
        let threshold = Double(cfg.warningThresholdPercent) / 100.0

        let effectiveReqCap = cfg.maxModelRequests > 0 ? (cfg.maxModelRequests + extraRequestsGranted) : 0
        if effectiveReqCap > 0 {
            let ratio = Double(taskRequests) / Double(effectiveReqCap)
            if ratio >= 1.0 && !pauseReportedForTask {
                pauseReportedForTask = true
                return UsageBudgetPause(
                    reason: "Reached limit of \(effectiveReqCap) model requests for this task.",
                    snapshot: snapshot()
                )
            }
            if ratio >= threshold && ratio < 1.0 && warnedReasons.insert("requests").inserted {
                activeWarning = "Usage notice: \(taskRequests)/\(effectiveReqCap) model requests used."
            }
        }

        let effectiveStepCap = cfg.maxSteps > 0 ? (cfg.maxSteps + extraStepsGranted) : 0
        if effectiveStepCap > 0 {
            let ratio = Double(taskSteps) / Double(effectiveStepCap)
            if ratio >= 1.0 && !pauseReportedForTask {
                pauseReportedForTask = true
                return UsageBudgetPause(
                    reason: "Reached limit of \(effectiveStepCap) steps for this task.",
                    snapshot: snapshot()
                )
            }
            if ratio >= threshold && ratio < 1.0 && warnedReasons.insert("steps").inserted {
                activeWarning = "Usage notice: \(taskSteps)/\(effectiveStepCap) steps used."
            }
        }

        if let baseCostCap = cfg.maxCostUSD, baseCostCap > 0, let cost = taskCost {
            let effectiveCostCap = baseCostCap + extraCostGranted
            let ratio = cost / effectiveCostCap
            if ratio >= 1.0 && !pauseReportedForTask {
                pauseReportedForTask = true
                return UsageBudgetPause(
                    reason: String(format: "Reached estimated cost limit ($%.4f / $%.4f).", cost, effectiveCostCap),
                    snapshot: snapshot()
                )
            }
            if ratio >= threshold && ratio < 1.0 && warnedReasons.insert("cost").inserted {
                activeWarning = String(format: "Usage notice: $%.4f / $%.4f estimated cost used.", cost, effectiveCostCap)
            }
        }

        return nil
    }
}
