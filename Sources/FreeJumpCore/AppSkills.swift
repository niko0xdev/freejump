import Foundation

public struct BuiltInAppSkill: Equatable, Sendable {
    public let id: String
    public let appName: String
    public let bundleIdentifiers: [String]
    public let aliases: [String]
    public let shortcuts: [String]
    public let fastPlaybook: String

    public init(
        id: String,
        appName: String,
        bundleIdentifiers: [String],
        aliases: [String],
        shortcuts: [String],
        fastPlaybook: String
    ) {
        self.id = id
        self.appName = appName
        self.bundleIdentifiers = bundleIdentifiers
        self.aliases = aliases
        self.shortcuts = shortcuts
        self.fastPlaybook = fastPlaybook
    }

    public func formattedPromptSection() -> String {
        let sc = shortcuts.joined(separator: ", ")
        return "Skill (\(appName)): Shortcuts: \(sc) | Playbook: \(fastPlaybook)"
    }
}

/// Curated, clean-room built-in macOS app skills giving the Fast GUI agent
/// instant shortcut knowledge and 1-step playbooks instead of trial-and-error.
public enum BuiltInAppSkillRegistry {
    public static let allSkills: [BuiltInAppSkill] = [
        BuiltInAppSkill(
            id: "slack",
            appName: "Slack",
            bundleIdentifiers: ["com.tinyspeck.slackmacgap"],
            aliases: ["slack"],
            shortcuts: ["cmd+shift+m (Activity)", "cmd+shift+a (Unreads)", "cmd+k (Quick Switcher)", "escape (Close search/modal)"],
            fastPlaybook: "Summarize visible messages immediately in 1 step. Never paginate search pages or scroll repeatedly. If a search bar blocks the view and isn't needed, press escape or cmd+shift+m once, then finish with done."
        ),
        BuiltInAppSkill(
            id: "mail",
            appName: "Mail",
            bundleIdentifiers: ["com.apple.mail"],
            aliases: ["mail", "apple mail", "email", "thư", "hộp thư"],
            shortcuts: ["cmd+1 (Inbox)", "cmd+shift+n (Check New Mail)", "cmd+option+f (Search)"],
            fastPlaybook: "Read visible Inbox dates, senders, and subjects immediately and emit done in 1 step. Only click an email if the user asked for full body details not visible in preview."
        ),
        BuiltInAppSkill(
            id: "messages",
            appName: "Messages",
            bundleIdentifiers: ["com.apple.MobileSMS"],
            aliases: ["messages", "imess", "imessage", "tin nhắn", "tin nhan"],
            shortcuts: ["cmd+f (Search conversations)", "escape (Clear search)"],
            fastPlaybook: "If the requested contact's messages are already visible, summarize immediately in 1 step (scroll up at most once only if today's earlier messages are clearly cut off). Otherwise click the contact in the sidebar or press cmd+f and search their name."
        ),
        BuiltInAppSkill(
            id: "chrome",
            appName: "Google Chrome",
            bundleIdentifiers: ["com.google.Chrome"],
            aliases: ["chrome", "google chrome"],
            shortcuts: ["cmd+l (Address bar)", "cmd+t (New tab)", "cmd+f (Find)", "cmd+shift+a (Search tabs)"],
            fastPlaybook: "Read visible page text immediately if the requested info is already shown. Use open_url for direct URLs or searches."
        ),
        BuiltInAppSkill(
            id: "safari",
            appName: "Safari",
            bundleIdentifiers: ["com.apple.Safari"],
            aliases: ["safari"],
            shortcuts: ["cmd+l (Address bar)", "cmd+t (New tab)", "cmd+f (Find)"],
            fastPlaybook: "Read visible page text immediately if already loaded; use open_url for direct navigation."
        ),
        BuiltInAppSkill(
            id: "arc",
            appName: "Arc",
            bundleIdentifiers: ["company.thebrowser.Browser"],
            aliases: ["arc"],
            shortcuts: ["cmd+t (Command bar)", "cmd+l (Address bar)", "cmd+f (Find)"],
            fastPlaybook: "Read visible page text immediately if already loaded; use cmd+t to jump to tabs or URLs."
        ),
        BuiltInAppSkill(
            id: "notes",
            appName: "Notes",
            bundleIdentifiers: ["com.apple.Notes"],
            aliases: ["notes", "ghi chú", "ghi chu"],
            shortcuts: ["cmd+n (New note)", "cmd+option+f (Search notes)"],
            fastPlaybook: "Read the visible note or list immediately; use cmd+option+f once to locate a note by title."
        ),
        BuiltInAppSkill(
            id: "finder",
            appName: "Finder",
            bundleIdentifiers: ["com.apple.finder"],
            aliases: ["finder"],
            shortcuts: ["cmd+shift+g (Go to Folder)", "cmd+f (Find)", "cmd+shift+d (Desktop)"],
            fastPlaybook: "Read the visible folder contents immediately; use cmd+shift+g to jump directly to a path."
        ),
        BuiltInAppSkill(
            id: "calendar",
            appName: "Calendar",
            bundleIdentifiers: ["com.apple.iCal"],
            aliases: ["calendar", "lịch"],
            shortcuts: ["cmd+t (Today)", "cmd+1 (Day)", "cmd+2 (Week)", "cmd+3 (Month)"],
            fastPlaybook: "Read visible today/week events immediately and emit done in 1 step."
        ),
        BuiltInAppSkill(
            id: "terminal",
            appName: "Terminal",
            bundleIdentifiers: ["com.apple.Terminal"],
            aliases: ["terminal"],
            shortcuts: ["cmd+k (Clear)", "cmd+t (New tab)"],
            fastPlaybook: "Read visible terminal output immediately without typing unnecessary commands."
        ),
        BuiltInAppSkill(
            id: "vscode",
            appName: "Visual Studio Code",
            bundleIdentifiers: ["com.microsoft.VSCode"],
            aliases: ["vscode", "vs code"],
            shortcuts: ["cmd+p (Quick Open)", "cmd+shift+p (Command Palette)", "cmd+shift+f (Search)"],
            fastPlaybook: "Read visible editor/panel text immediately; use cmd+p to open a known file directly."
        )
    ]

    public static func skill(
        forAppName appName: String,
        bundleIdentifier: String? = nil,
        userPacks: [AppSkillPack] = []
    ) -> BuiltInAppSkill? {
        let bid = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let cleaned = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // User packs with overrideBuiltIn == true take precedence over built-in skills.
        if !userPacks.isEmpty {
            if let overridePack = userPacks.first(where: { $0.overrideBuiltIn && packMatches($0, appName: cleaned, bundleID: bid) }) {
                return overridePack.asBuiltInSkill()
            }
        }

        if !bid.isEmpty {
            if let match = allSkills.first(where: { $0.bundleIdentifiers.contains(where: { $0.lowercased() == bid }) }) {
                return match
            }
        }
        if !cleaned.isEmpty {
            if let exact = allSkills.first(where: {
                $0.appName.lowercased() == cleaned || $0.aliases.contains(cleaned)
            }) {
                return exact
            }
        }

        // Fallback to non-override user packs for unlisted apps.
        if !userPacks.isEmpty,
           let userPack = userPacks.first(where: { packMatches($0, appName: cleaned, bundleID: bid) }) {
            return userPack.asBuiltInSkill()
        }
        return nil
    }

    private static func packMatches(_ pack: AppSkillPack, appName: String, bundleID: String) -> Bool {
        if !bundleID.isEmpty && pack.bundleIdentifiers.contains(where: { $0.lowercased() == bundleID }) {
            return true
        }
        if !appName.isEmpty {
            if pack.appName.lowercased() == appName { return true }
            if pack.aliases.contains(where: { $0.lowercased() == appName }) { return true }
        }
        return false
    }
}

/// Zero-LLM pre-router that detects when a user prompt unambiguously targets a single
/// known macOS app so FreeJump can bring it to front BEFORE Step 1 captures the screen,
/// eliminating an entire LLM round-trip (~3–10 seconds saved per task).
public enum AppIntentPreRouter {
    private static let explicitActionVerbs: [String] = [
        "open", "mở", "bật", "check", "kiểm tra", "xem", "summary", "summarize",
        "tóm tắt", "đọc", "read", "nhắn", "gửi", "send"
    ]

    private static let codingIndicators: [String] = [
        "write a ", "viết code", "implement ", "python ", "swift ", "javascript",
        "typescript", "function ", "sql ", "regex ", "algorithm "
    ]

    public static func detectSingleTargetApp(from prompt: String) -> BuiltInAppSkill? {
        let lower = prompt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return nil }

        let hasExplicitVerb = explicitActionVerbs.contains { containsPhrase(lower, phrase: $0) }
        if !hasExplicitVerb && codingIndicators.contains(where: { lower.contains($0) }) {
            return nil
        }
        // Skip Apple Mail pre-activation when the user explicitly says "gmail" (browser web app).
        let mentionsGmail = containsPhrase(lower, phrase: "gmail")

        var matched: [BuiltInAppSkill] = []
        var seenIDs = Set<String>()
        for skill in BuiltInAppSkillRegistry.allSkills {
            if skill.id == "mail" && mentionsGmail {
                continue
            }
            if skill.aliases.contains(where: { containsPhrase(lower, phrase: $0) }) ||
                containsPhrase(lower, phrase: skill.appName.lowercased()) {
                if seenIDs.insert(skill.id).inserted {
                    matched.append(skill)
                }
            }
        }
        return matched.count == 1 ? matched.first : nil
    }

    private static func containsPhrase(_ text: String, phrase: String) -> Bool {
        guard !phrase.isEmpty else { return false }
        var searchStart = text.startIndex
        while let range = text.range(of: phrase, range: searchStart..<text.endIndex) {
            let beforeOK: Bool
            if range.lowerBound == text.startIndex {
                beforeOK = true
            } else {
                let prev = text[text.index(before: range.lowerBound)]
                beforeOK = !prev.isLetter && !prev.isNumber
            }
            let afterOK: Bool
            if range.upperBound == text.endIndex {
                afterOK = true
            } else {
                let next = text[range.upperBound]
                afterOK = !next.isLetter && !next.isNumber
            }
            if beforeOK && afterOK {
                return true
            }
            searchStart = range.upperBound
        }
        return false
    }
}
