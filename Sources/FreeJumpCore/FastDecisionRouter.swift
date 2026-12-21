import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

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

    #if canImport(FoundationModels)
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
