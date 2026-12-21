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
        ),
        BuiltInAppSkill(
            id: "telegram",
            appName: "Telegram",
            bundleIdentifiers: ["ru.keepcoder.Telegram", "org.telegram.desktop"],
            aliases: ["telegram", "tele"],
            shortcuts: ["cmd+k (Search chats)", "escape (Close search/modal)", "cmd+down (Next chat)"],
            fastPlaybook: "Summarize visible chats or messages immediately in 1 step. Use cmd+k once only if the requested chat is not visible."
        ),
        BuiltInAppSkill(
            id: "discord",
            appName: "Discord",
            bundleIdentifiers: ["com.hnc.Discord"],
            aliases: ["discord"],
            shortcuts: ["cmd+k (Quick Switcher)", "escape (Mark/close modal)", "cmd+f (Search channel)"],
            fastPlaybook: "Summarize visible channel/DM messages immediately in 1 step. Use cmd+k once if you need to switch servers or DMs."
        ),
        BuiltInAppSkill(
            id: "whatsapp",
            appName: "WhatsApp",
            bundleIdentifiers: ["net.whatsapp.WhatsApp"],
            aliases: ["whatsapp"],
            shortcuts: ["cmd+f (Search chats)", "escape (Close search)"],
            fastPlaybook: "Summarize visible conversations immediately in 1 step; use cmd+f once to locate a specific contact."
        ),
        BuiltInAppSkill(
            id: "zalo",
            appName: "Zalo",
            bundleIdentifiers: ["com.vng.zalo"],
            aliases: ["zalo"],
            shortcuts: ["cmd+f (Search)", "escape (Close modal)"],
            fastPlaybook: "Summarize visible chats immediately in 1 step; use cmd+f once to locate a contact or group."
        ),
        BuiltInAppSkill(
            id: "notion",
            appName: "Notion",
            bundleIdentifiers: ["notion.id"],
            aliases: ["notion"],
            shortcuts: ["cmd+k (Quick Find)", "cmd+p (Search)", "cmd+f (Find in page)"],
            fastPlaybook: "Read the visible Notion page immediately; use cmd+k once to jump to another page."
        ),
        BuiltInAppSkill(
            id: "reminders",
            appName: "Reminders",
            bundleIdentifiers: ["com.apple.reminders"],
            aliases: ["reminders", "nhắc nhở", "nhac nho"],
            shortcuts: ["cmd+n (New reminder)", "cmd+f (Search)", "cmd+1 (Today)"],
            fastPlaybook: "Read visible reminders immediately and emit done in 1 step."
        ),
        BuiltInAppSkill(
            id: "system_settings",
            appName: "System Settings",
            bundleIdentifiers: ["com.apple.systempreferences"],
            aliases: ["system settings", "system preferences", "cài đặt hệ thống", "cài đặt mac"],
            shortcuts: ["cmd+f (Search settings)"],
            fastPlaybook: "Read the visible settings pane immediately; use cmd+f once to jump to a specific setting."
        ),
        BuiltInAppSkill(
            id: "cursor",
            appName: "Cursor",
            bundleIdentifiers: ["com.todesktop.230313mzl4w4u92"],
            aliases: ["cursor"],
            shortcuts: ["cmd+p (Quick Open)", "cmd+shift+p (Command Palette)", "cmd+shift+f (Search)"],
            fastPlaybook: "Read visible editor/panel text immediately; use cmd+p to jump to a file directly."
        ),
        BuiltInAppSkill(
            id: "xcode",
            appName: "Xcode",
            bundleIdentifiers: ["com.apple.dt.Xcode"],
            aliases: ["xcode"],
            shortcuts: ["cmd+shift+o (Open Quickly)", "cmd+shift+f (Find in Project)", "cmd+b (Build)"],
            fastPlaybook: "Read visible editor, navigator, or build log immediately; use cmd+shift+o to jump to a symbol or file."
        ),
        BuiltInAppSkill(
            id: "zed",
            appName: "Zed",
            bundleIdentifiers: ["dev.zed.Zed"],
            aliases: ["zed"],
            shortcuts: ["cmd+p (File Finder)", "cmd+shift+p (Command Palette)", "cmd+shift+f (Project Search)"],
            fastPlaybook: "Read visible editor text immediately; use cmd+p to open a file directly."
        ),
        BuiltInAppSkill(
            id: "activity_monitor",
            appName: "Activity Monitor",
            bundleIdentifiers: ["com.apple.ActivityMonitor"],
            aliases: ["activity monitor"],
            shortcuts: ["cmd+1 (CPU)", "cmd+2 (Memory)", "cmd+f (Filter)"],
            fastPlaybook: "Read visible CPU/memory process rows immediately and emit done in 1 step."
        ),
        BuiltInAppSkill(
            id: "spotify",
            appName: "Spotify",
            bundleIdentifiers: ["com.spotify.client"],
            aliases: ["spotify"],
            shortcuts: ["space (Play/Pause)", "cmd+l (Search)", "cmd+right (Next Track)"],
            fastPlaybook: "Read visible playback/library state immediately; use cmd+l once to search tracks or playlists."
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
        if matched.count > 1, matched.contains(where: { $0.id == "messages" }) {
            let explicitMessages = ["messages", "imess", "imessage"].contains { containsPhrase(lower, phrase: $0) }
            let otherMessagingIDs: Set<String> = ["slack", "telegram", "discord", "whatsapp", "zalo"]
            let hasOtherMessaging = matched.contains { otherMessagingIDs.contains($0.id) }
            if !explicitMessages && hasOtherMessaging {
                matched.removeAll { $0.id == "messages" }
            }
        }
        return matched.count == 1 ? matched.first : nil
    }

    private static let readOnlyCheckVerbs: [String] = [
        "check", "kiểm tra", "xem", "đọc", "read", "summary", "summarize",
        "tóm tắt", "status", "unread", "tin nhắn mới", "có gì mới", "what's new"
    ]

    private static let mutatingIntentVerbs: [String] = [
        "send", "gửi", "reply", "trả lời", "nhắn cho", "nhắn tin cho",
        "nhắn slack", "nhắn telegram", "nhắn discord", "nhắn zalo",
        "nhắn whatsapp", "nhắn imess", "nhắn messages",
        "viết", "write", "type", "gõ", "click", "bấm", "nhấn", "delete", "xóa", "xoá",
        "close", "đóng", "create", "tạo", "edit", "sửa", "open url", "mở link", "mở trang"
    ]

    /// True when the prompt looks like a read-only inspection/summary request
    /// that can safely read an already-running app in the background without stealing focus.
    public static func isReadOnlyCheckIntent(_ prompt: String) -> Bool {
        let lower = prompt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        // Remove the Vietnamese noun "tin nhắn" / "tin nhan" ("messages") so "xem tin nhắn slack"
        // is not confused with the mutating verb "nhắn slack" ("send a message on Slack").
        let strippedNouns = lower
            .replacingOccurrences(of: "tin nhắn", with: " ")
            .replacingOccurrences(of: "tin nhan", with: " ")
        if mutatingIntentVerbs.contains(where: { containsPhrase(strippedNouns, phrase: $0) }) {
            return false
        }
        return readOnlyCheckVerbs.contains(where: { containsPhrase(lower, phrase: $0) })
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
