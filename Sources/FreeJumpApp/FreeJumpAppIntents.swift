import Foundation
import AppIntents
import FreeJumpCore

@available(macOS 14.0, *)
struct AskFreeJumpIntent: AppIntent {
    static var title: LocalizedStringResource = "Ask FreeJump"
    static var description = IntentDescription("Prefills the FreeJump floating pill with a prompt. External intents never auto-execute mutating Mac actions.")
    static var openAppWhenRun: Bool = true

    @Parameter(title: "Prompt")
    var prompt: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let safe = URLSchemeRouter.sanitisePrompt(prompt)
        NotificationCenter.default.post(
            name: .freeJumpExternalPrefill,
            object: nil,
            userInfo: ["prompt": safe, "guideMode": false]
        )
        return .result(dialog: "Ready in FreeJump.")
    }
}

@available(macOS 14.0, *)
struct GuideMeFreeJumpIntent: AppIntent {
    static var title: LocalizedStringResource = "Guide Me with FreeJump"
    static var description = IntentDescription("Opens FreeJump in Read-Only Guide mode with visual overlays.")
    static var openAppWhenRun: Bool = true

    @Parameter(title: "Question")
    var question: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let safe = URLSchemeRouter.sanitisePrompt(question)
        NotificationCenter.default.post(
            name: .freeJumpExternalPrefill,
            object: nil,
            userInfo: ["prompt": safe, "guideMode": true]
        )
        return .result(dialog: "FreeJump Guide mode ready.")
    }
}

@available(macOS 14.0, *)
struct FreeJumpShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskFreeJumpIntent(),
            phrases: ["Ask \(.applicationName)"],
            shortTitle: "Ask FreeJump",
            systemImageName: "sparkles"
        )
        AppShortcut(
            intent: GuideMeFreeJumpIntent(),
            phrases: ["Guide me with \(.applicationName)"],
            shortTitle: "Guide Me",
            systemImageName: "eye"
        )
    }
}

extension Notification.Name {
    static let freeJumpExternalPrefill = Notification.Name("io.github.niko0xdev.freejump.externalPrefill")
    static let freeJumpExternalDoctor = Notification.Name("io.github.niko0xdev.freejump.externalDoctor")
    static let freeJumpSummonShortcutChanged = Notification.Name("io.github.niko0xdev.freejump.summonShortcutChanged")
    static let freeJumpExternalMCPChanged = Notification.Name("io.github.niko0xdev.freejump.externalMCPChanged")
}
