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
            fastPlaybook: "Goal-driven workflow: use cmd+k to jump directly to the requested channel or DM, cmd+shift+a for unreads, or cmd+shift+m for Activity. Open threads when full context is needed, scroll if earlier messages are cut off, and verify replies/actions before finishing. Use escape to close stray search bars or modals."
        ),
        BuiltInAppSkill(
            id: "mail",
            appName: "Mail",
            bundleIdentifiers: ["com.apple.mail"],
            aliases: ["mail", "apple mail", "email", "thư", "hộp thư"],
            shortcuts: ["cmd+1 (Inbox)", "cmd+shift+n (Check New Mail)", "cmd+option+f (Search)"],
            fastPlaybook: "Use cmd+option+f to locate specific emails, open the full message when details matter, and check Inbox/Sent or refresh with cmd+shift+n as needed. You can also read unread counts/recent headers quickly with applescript \"mail_unread_count\" or \"mail_recent_messages\". When composing, verify recipient, subject, and body before sending."
        ),
        BuiltInAppSkill(
            id: "messages",
            appName: "Messages",
            bundleIdentifiers: ["com.apple.MobileSMS"],
            aliases: ["messages", "imess", "imessage", "tin nhắn", "tin nhan"],
            shortcuts: ["cmd+f (Search conversations)", "escape (Clear search)"],
            fastPlaybook: "If the requested contact isn't open, click them in the sidebar or press cmd+f to search their name. Scroll up when earlier messages in the requested timeframe are cut off. When asked to send a message, verify the active conversation matches the recipient before typing or sending."
        ),
        BuiltInAppSkill(
            id: "chrome",
            appName: "Google Chrome",
            bundleIdentifiers: ["com.google.Chrome"],
            aliases: ["chrome", "google chrome"],
            shortcuts: ["cmd+l (Address bar)", "cmd+t (New tab)", "cmd+f (Find)", "cmd+shift+a (Search tabs)"],
            fastPlaybook: "Use open_url for direct navigation or searches, and try browser_read / browser_nav when debugging port is active. Scroll, click links, fill forms, and wait for pages to finish loading until the full requested data or action is confirmed on screen."
        ),
        BuiltInAppSkill(
            id: "safari",
            appName: "Safari",
            bundleIdentifiers: ["com.apple.Safari"],
            aliases: ["safari"],
            shortcuts: ["cmd+l (Address bar)", "cmd+t (New tab)", "cmd+f (Find)"],
            fastPlaybook: "Use open_url or safari_nav for direct navigation, and safari_read to extract structured page text when available. Scroll, follow links, wait for loads, and verify the final page state before finishing."
        ),
        BuiltInAppSkill(
            id: "arc",
            appName: "Arc",
            bundleIdentifiers: ["company.thebrowser.Browser"],
            aliases: ["arc"],
            shortcuts: ["cmd+t (Command bar)", "cmd+l (Address bar)", "cmd+f (Find)"],
            fastPlaybook: "Use cmd+t to jump to tabs or URLs, or open_url to navigate directly. Scroll, follow links, interact with forms, and wait for pages to load until the user's goal is completely verified."
        ),
        BuiltInAppSkill(
            id: "notes",
            appName: "Notes",
            bundleIdentifiers: ["com.apple.Notes"],
            aliases: ["notes", "ghi chú", "ghi chu"],
            shortcuts: ["cmd+n (New note)", "cmd+option+f (Search notes)"],
            fastPlaybook: "Use cmd+option+f to search notes by title (or applescript \"notes_list_titles\" / \"notes_read_note\"). Scroll through long notes when needed. When creating or editing a note, verify the saved text appears inside the note before finishing."
        ),
        BuiltInAppSkill(
            id: "finder",
            appName: "Finder",
            bundleIdentifiers: ["com.apple.finder"],
            aliases: ["finder"],
            shortcuts: ["cmd+shift+g (Go to Folder)", "cmd+f (Find)", "cmd+shift+d (Desktop)"],
            fastPlaybook: "Use cmd+shift+g to jump directly to a folder path, or cmd+f to search files. Navigate subfolders and inspect details until you find or organize the requested items, and verify the resulting folder state before finishing."
        ),
        BuiltInAppSkill(
            id: "calendar",
            appName: "Calendar",
            bundleIdentifiers: ["com.apple.iCal"],
            aliases: ["calendar", "lịch"],
            shortcuts: ["cmd+t (Today)", "cmd+1 (Day)", "cmd+2 (Week)", "cmd+3 (Month)"],
            fastPlaybook: "Switch views (cmd+1 Day, cmd+2 Week, cmd+3 Month, cmd+t Today) or use applescript \"calendar_today_events\" to gather the requested schedule. Open specific events when full details (attendees, notes, links) are needed, and verify created/updated events."
        ),
        BuiltInAppSkill(
            id: "terminal",
            appName: "Terminal",
            bundleIdentifiers: ["com.apple.Terminal"],
            aliases: ["terminal"],
            shortcuts: ["cmd+k (Clear)", "cmd+t (New tab)"],
            fastPlaybook: "Inspect existing output first, run only safe non-destructive commands when needed to fulfill the user's goal, wait for long-running commands to finish, and verify the output before answering."
        ),
        BuiltInAppSkill(
            id: "vscode",
            appName: "Visual Studio Code",
            bundleIdentifiers: ["com.microsoft.VSCode"],
            aliases: ["vscode", "vs code"],
            shortcuts: ["cmd+p (Quick Open)", "cmd+shift+p (Command Palette)", "cmd+shift+f (Search)"],
            fastPlaybook: "Use cmd+p to open a file directly, cmd+shift+f to search across the project, or cmd+shift+p for commands. Scroll and inspect full context until the task is complete and verified."
        ),
        BuiltInAppSkill(
            id: "telegram",
            appName: "Telegram",
            bundleIdentifiers: ["ru.keepcoder.Telegram", "org.telegram.desktop"],
            aliases: ["telegram", "tele"],
            shortcuts: ["cmd+k (Search chats)", "escape (Close search/modal)", "cmd+down (Next chat)"],
            fastPlaybook: "Use cmd+k to jump to the requested chat, contact, or group. Scroll up when earlier messages in the requested period are cut off, and verify the active chat name before sending any message."
        ),
        BuiltInAppSkill(
            id: "discord",
            appName: "Discord",
            bundleIdentifiers: ["com.hnc.Discord"],
            aliases: ["discord"],
            shortcuts: ["cmd+k (Quick Switcher)", "escape (Mark/close modal)", "cmd+f (Search channel)"],
            fastPlaybook: "Use cmd+k to switch servers or DMs and cmd+f to search channel history. Open threads or scroll when needed to gather full context, and verify the target channel before sending."
        ),
        BuiltInAppSkill(
            id: "whatsapp",
            appName: "WhatsApp",
            bundleIdentifiers: ["net.whatsapp.WhatsApp"],
            aliases: ["whatsapp"],
            shortcuts: ["cmd+f (Search chats)", "escape (Close search)"],
            fastPlaybook: "Use cmd+f to find the requested contact or group. Scroll to read full history for the asked timeframe, and double-check the active recipient before sending any reply."
        ),
        BuiltInAppSkill(
            id: "zalo",
            appName: "Zalo",
            bundleIdentifiers: ["com.vng.zalo"],
            aliases: ["zalo"],
            shortcuts: ["cmd+f (Search)", "escape (Close modal)"],
            fastPlaybook: "Use cmd+f to locate the requested contact or group. Scroll up if earlier messages are cut off, dismiss popups with escape, and confirm the recipient before sending any message."
        ),
        BuiltInAppSkill(
            id: "notion",
            appName: "Notion",
            bundleIdentifiers: ["notion.id"],
            aliases: ["notion"],
            shortcuts: ["cmd+k (Quick Find)", "cmd+p (Search)", "cmd+f (Find in page)"],
            fastPlaybook: "Use cmd+k to jump to the target page or database and cmd+f to find sections inside long pages. Scroll, expand toggles, create/edit blocks as requested, and verify saved changes before finishing."
        ),
        BuiltInAppSkill(
            id: "reminders",
            appName: "Reminders",
            bundleIdentifiers: ["com.apple.reminders"],
            aliases: ["reminders", "nhắc nhở", "nhac nho"],
            shortcuts: ["cmd+n (New reminder)", "cmd+f (Search)", "cmd+1 (Today)"],
            fastPlaybook: "Use cmd+1 for Today, cmd+f to find a reminder, or applescript \"reminders_list_open\" to list open items quickly. Use cmd+n to create reminders and verify the new/updated item appears in the list."
        ),
        BuiltInAppSkill(
            id: "system_settings",
            appName: "System Settings",
            bundleIdentifiers: ["com.apple.systempreferences"],
            aliases: ["system settings", "system preferences", "cài đặt hệ thống", "cài đặt mac"],
            shortcuts: ["cmd+f (Search settings)"],
            fastPlaybook: "Use cmd+f to jump directly to the requested setting pane, navigate into sub-panes as needed, adjust non-security settings requested by the user, and verify the new toggle/value on screen."
        ),
        BuiltInAppSkill(
            id: "cursor",
            appName: "Cursor",
            bundleIdentifiers: ["com.todesktop.230313mzl4w4u92"],
            aliases: ["cursor"],
            shortcuts: ["cmd+p (Quick Open)", "cmd+shift+p (Command Palette)", "cmd+shift+f (Search)"],
            fastPlaybook: "Use cmd+p to jump to a file directly, cmd+shift+f for project search, or cmd+shift+p for commands. Scroll and verify changes before finishing."
        ),
        BuiltInAppSkill(
            id: "xcode",
            appName: "Xcode",
            bundleIdentifiers: ["com.apple.dt.Xcode"],
            aliases: ["xcode"],
            shortcuts: ["cmd+shift+o (Open Quickly)", "cmd+shift+f (Find in Project)", "cmd+b (Build)"],
            fastPlaybook: "Use cmd+shift+o to jump to a file/symbol, cmd+shift+f for project search, and wait for builds/indexing to complete before verifying the navigator or build log."
        ),
        BuiltInAppSkill(
            id: "zed",
            appName: "Zed",
            bundleIdentifiers: ["dev.zed.Zed"],
            aliases: ["zed"],
            shortcuts: ["cmd+p (File Finder)", "cmd+shift+p (Command Palette)", "cmd+shift+f (Project Search)"],
            fastPlaybook: "Use cmd+p to open a file directly, cmd+shift+f to search across files, and verify the final editor/panel state before finishing."
        ),
        BuiltInAppSkill(
            id: "activity_monitor",
            appName: "Activity Monitor",
            bundleIdentifiers: ["com.apple.ActivityMonitor"],
            aliases: ["activity monitor"],
            shortcuts: ["cmd+1 (CPU)", "cmd+2 (Memory)", "cmd+f (Filter)"],
            fastPlaybook: "Switch between CPU (cmd+1) and Memory (cmd+2) or filter with cmd+f to inspect the requested processes accurately before summarizing."
        ),
        BuiltInAppSkill(
            id: "spotify",
            appName: "Spotify",
            bundleIdentifiers: ["com.spotify.client"],
            aliases: ["spotify"],
            shortcuts: ["space (Play/Pause)", "cmd+l (Search)", "cmd+right (Next Track)"],
            fastPlaybook: "Use cmd+l to search tracks, albums, or playlists; select and start playback when requested; and verify the now-playing track/status before finishing."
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
