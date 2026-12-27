import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

public struct MidLoopDecision: Equatable, Sendable {
    public let pageLoading: Double
    public let sheetOpening: Double
    public let stepDone: Double
    public let riskScore: Double
    public let shouldWait: Bool
    public let reason: String?

    public init(
        pageLoading: Double,
        sheetOpening: Double,
        stepDone: Double,
        riskScore: Double,
        shouldWait: Bool,
        reason: String? = nil
    ) {
        self.pageLoading = min(1.0, max(0.0, pageLoading))
        self.sheetOpening = min(1.0, max(0.0, sheetOpening))
        self.stepDone = min(1.0, max(0.0, stepDone))
        self.riskScore = min(1.0, max(0.0, riskScore))
        self.shouldWait = shouldWait
        self.reason = reason
    }
}

public enum FastDecisionResult: Equatable, Sendable {
    case instantLocal(LocalInstantAction)
    case needsVision
    case pureAXSufficient
    case needsConfirmation(IrreversibleActionCategory)
}

/// Fast two-tier pre-flight router inspired by Freefall's decider pattern.
/// Uses Apple's on-device `FoundationModels` when available on macOS 26+ and falls back
/// immediately to deterministic Swift heuristics on macOS 14–15 or when unavailable.
public actor OnDeviceFastDecider {
    public static let shared = OnDeviceFastDecider()

    private let visualKeywords: [String] = [
        "screenshot", "screen", "image", "photo", "chart", "graph", "color", "colour",
        "layout", "design", "icon", "picture", "look at", "what does it look",
        "ảnh", "hình", "biểu đồ", "màu", "bố cục", "chụp màn hình", "nhìn xem"
    ]

    private let allowFoundationModels: Bool

    public init(allowFoundationModels: Bool = true) {
        self.allowFoundationModels = allowFoundationModels
    }

    public func classify(prompt: String, permissionMode: PermissionMode) async -> FastDecisionResult {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .pureAXSufficient }

        // 1. Zero-latency instant local command check.
        if permissionMode != .readOnly && permissionMode != .dryRun,
           let instant = LocalInstantCommandRouter.match(trimmed) {
            return .instantLocal(instant)
        }

        // 2. Irreversible safety classification check.
        if let irrev = IrreversibleActionClassifier.classify(
            call: .click(x: 0, y: 0, button: "left", clicks: 1),
            elementLabel: trimmed
        ) {
            return .needsConfirmation(irrev.category)
        }

        // 3. Visual keyword heuristic check (sub-millisecond).
        let lowered = trimmed.lowercased()
        if visualKeywords.contains(where: { lowered.contains($0) }) {
            return .needsVision
        }

        // 4. Optional Apple on-device FoundationModels refinement on macOS 26+.
        #if canImport(FoundationModels)
        if allowFoundationModels, #available(macOS 26.0, *) {
            if let modelDecision = await classifyWithFoundationModels(trimmed) {
                return modelDecision
            }
        }
        #endif

        return .pureAXSufficient
    }

    /// Mid-loop fast decision evaluation (FreeFall `decide/` parity):
    /// answers `pageLoading`, `sheetOpening`, `stepDone`, `riskScore`, and `shouldWait`
    /// in `<1ms` deterministically, with optional macOS 26+ on-device refinement when uncertain.
    public func evaluateMidLoop(
        goal: String,
        actionSummary: String,
        axElementsChanged: Bool,
        busyIndicatorPresent: Bool,
        frameStillChanging: Bool,
        spinnerActive: Bool,
        recentWindowAppeared: Bool,
        irreversibleCategory: IrreversibleActionCategory? = nil
    ) async -> MidLoopDecision {
        var pageLoading: Double = 0.05
        if busyIndicatorPresent { pageLoading = max(pageLoading, 0.90) }
        if spinnerActive { pageLoading = max(pageLoading, 0.85) }
        if frameStillChanging { pageLoading = max(pageLoading, 0.72) }
        let lowerAction = actionSummary.lowercased()
        if !axElementsChanged && (lowerAction.contains("open_url") || lowerAction.contains("navigate") || lowerAction.contains("return")) {
            pageLoading = max(pageLoading, 0.50)
        }

        let sheetOpening: Double = recentWindowAppeared ? 0.82 : 0.05
        let stepDone: Double
        if busyIndicatorPresent || spinnerActive {
            stepDone = 0.10
        } else if axElementsChanged && !frameStillChanging {
            stepDone = 0.72
        } else if axElementsChanged {
            stepDone = 0.45
        } else {
            stepDone = 0.20
        }

        let riskScore: Double
        switch irreversibleCategory {
        case .delete, .purchase, .accountOrSecurity:
            riskScore = 0.95
        case .send, .post, .shellOrShortcut:
            riskScore = 0.85
        case nil:
            riskScore = 0.05
        }

        var shouldWait = (pageLoading >= 0.70 || sheetOpening >= 0.70 || frameStillChanging || spinnerActive || busyIndicatorPresent)
        var reason: String?
        if busyIndicatorPresent {
            reason = "ax_busy_indicator"
        } else if spinnerActive {
            reason = "spinner_active"
        } else if sheetOpening >= 0.70 {
            reason = "sheet_opening"
        } else if frameStillChanging {
            reason = "screen_still_changing"
        }

        #if canImport(FoundationModels)
        if allowFoundationModels, !shouldWait, pageLoading >= 0.30, pageLoading < 0.70, #available(macOS 26.0, *) {
            if let refinedWait = await refineWaitWithFoundationModels(goal: goal, actionSummary: actionSummary) {
                shouldWait = refinedWait
                if refinedWait {
                    pageLoading = 0.75
                    reason = "on_device_model_wait"
                }
            }
        }
        #endif

        return MidLoopDecision(
            pageLoading: pageLoading,
            sheetOpening: sheetOpening,
            stepDone: stepDone,
            riskScore: riskScore,
            shouldWait: shouldWait,
            reason: reason
        )
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    private func refineWaitWithFoundationModels(goal: String, actionSummary: String) async -> Bool? {
        let model = SystemLanguageModel.default
        guard model.isAvailable else { return nil }
        return await withTaskGroup(of: Bool?.self) { group in
            group.addTask {
                do {
                    let session = LanguageModelSession(
                        instructions: "Reply with exactly one word: WAIT if the UI is likely still loading or animating after the action; otherwise ACT."
                    )
                    let prompt = "Goal: \(goal.prefix(160))\nAction: \(actionSummary.prefix(160))"
                    let response = try await session.respond(to: prompt)
                    let verdict = response.content.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                    if verdict.hasPrefix("WAIT") { return true }
                    if verdict.hasPrefix("ACT") { return false }
                    return nil
                } catch {
                    return nil
                }
            }
            group.addTask {
                try? await Task.sleep(for: .milliseconds(400))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    @available(macOS 26.0, *)
    private func classifyWithFoundationModels(_ prompt: String) async -> FastDecisionResult? {
        let model = SystemLanguageModel.default
        guard model.isAvailable else { return nil }
        do {
            let session = LanguageModelSession(
                instructions: "Reply with exactly one word: VISION if the macOS task requires inspecting pixels, images, charts, colors, or layout; otherwise TEXT."
            )
            let response = try await session.respond(to: String(prompt.prefix(300)))
            let verdict = response.content.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let firstWord = verdict.split(whereSeparator: { !$0.isLetter }).first.map(String.init) ?? ""
            if firstWord == "VISION" {
                return .needsVision
            }
            if firstWord == "TEXT" {
                return .pureAXSufficient
            }
            return nil
        } catch {
            return nil
        }
    }
    #endif
}
