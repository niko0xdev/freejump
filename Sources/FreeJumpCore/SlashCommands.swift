import Foundation

/// Persists the user-customizable global summon hotkey (default `⌥ Space`).
public final class SummonShortcutPreferences: @unchecked Sendable {
    public static let shared = SummonShortcutPreferences()
    public static let storageKey = "io.github.niko0xdev.freejump.summon-shortcut"

    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var shortcut: TalkShortcut {
        get {
            lock.lock()
            defer { lock.unlock() }
            guard let data = defaults.data(forKey: Self.storageKey),
                  let decoded = try? JSONDecoder().decode(TalkShortcut.self, from: data),
                  Self.validate(decoded, voiceShortcut: nil) == nil else {
                return .openPanel
            }
            return decoded
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(data, forKey: Self.storageKey)
        }
    }

    public func resetToDefault() {
        shortcut = .openPanel
    }

    public enum ValidationError: Equatable, Sendable {
        case needsModifier
        case reservedBySystem
        case sameAsVoiceShortcut
    }

    public static func validate(_ candidate: TalkShortcut, voiceShortcut: TalkShortcut?) -> ValidationError? {
        let meaningful = candidate.modifiers & (TalkShortcut.command | TalkShortcut.option | TalkShortcut.control)
        if meaningful == 0 {
            return .needsModifier
        }
        if TalkShortcut.reserved.contains(candidate) {
            return .reservedBySystem
        }
        if let voiceShortcut, candidate == voiceShortcut {
            return .sameAsVoiceShortcut
        }
        return nil
    }
}

/// Built-in slash commands runnable straight from the floating pill or chat composer.
public enum BuiltInSlashCommand: String, CaseIterable, Codable, Identifiable, Sendable {
    case guide = "guide"
    case dry = "dry"
    case ask = "ask"
    case auto = "auto"
    case lock = "lock"
    case unlock = "unlock"
    case record = "record"
    case brief = "brief"
    case demo = "demo"
    case clear = "clear"
    case fast = "fast"
    case quality = "quality"
    case export = "export"
    case chats = "chats"
    case vault = "vault"

    public var id: String { rawValue }

    public var trigger: String { "/\(rawValue)" }

    public var localizationTitleKey: String { "slash.\(rawValue).title" }
    public var localizationHintKey: String { "slash.\(rawValue).hint" }

    public var acceptsArgument: Bool {
        switch self {
        case .guide, .dry, .ask, .auto, .lock, .brief:
            return true
        case .unlock, .record, .demo, .clear, .fast, .quality, .export, .chats, .vault:
            return false
        }
    }
}

/// User-saved reusable prompt template triggered by `/<trigger>`.
public struct PromptSnippet: Codable, Equatable, Identifiable, Sendable {
    public static let maxTriggerLength = 24
    public static let maxTitleLength = 60
    public static let maxTemplateLength = 1000
    public static let maxCount = 50

    public let id: UUID
    public var trigger: String
    public var title: String
    public var template: String

    public init(id: UUID = UUID(), trigger: String, title: String, template: String) {
        self.id = id
        self.trigger = Self.normalizeTrigger(trigger)
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.template = template.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func normalizeTrigger(_ raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while cleaned.hasPrefix("/") { cleaned.removeFirst() }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        cleaned = String(cleaned.unicodeScalars.filter { allowed.contains($0) })
        return String(cleaned.prefix(maxTriggerLength))
    }

    public func expanding(with argument: String) -> String {
        let trimmed = argument.trimmingCharacters(in: .whitespacesAndNewlines)
        if template.contains("{{input}}") {
            return template.replacingOccurrences(of: "{{input}}", with: trimmed)
        }
        return trimmed.isEmpty ? template : "\(template)\n\n\(trimmed)"
    }
}

public enum PromptSnippetStoreError: Error, Equatable, Sendable {
    case invalidTrigger
    case reservedTrigger(String)
    case emptyTitle
    case emptyTemplate
    case templateTooLong
    case limitReached
    case rejectedByHygiene(String)
}

/// JSON store for saved prompt snippets (`0600`), guarded against control/bidi chars and secrets.
public final class PromptSnippetStore: @unchecked Sendable {
    public static let shared = PromptSnippetStore()

    private let fileURL: URL
    private let lock = NSLock()
    private var cached: [PromptSnippet]

    public init(fileURL: URL? = nil) {
        let resolved: URL
        if let fileURL {
            resolved = fileURL
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            resolved = support.appendingPathComponent("FreeJump", isDirectory: true)
                .appendingPathComponent("snippets.json")
        }
        self.fileURL = resolved
        self.cached = Self.loadFromDisk(resolved)
    }

    public var snippets: [PromptSnippet] {
        lock.lock()
        defer { lock.unlock() }
        return cached
    }

    @discardableResult
    public func upsert(_ snippet: PromptSnippet) throws -> PromptSnippet {
        let trigger = PromptSnippet.normalizeTrigger(snippet.trigger)
        guard !trigger.isEmpty else { throw PromptSnippetStoreError.invalidTrigger }
        if BuiltInSlashCommand(rawValue: trigger) != nil {
            throw PromptSnippetStoreError.reservedTrigger(trigger)
        }
        let title = ElementTextHygiene.clean(snippet.title).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw PromptSnippetStoreError.emptyTitle }
        let template = snippet.template.replacingOccurrences(of: "\u{202A}", with: "")
            .replacingOccurrences(of: "\u{202B}", with: "")
            .replacingOccurrences(of: "\u{202C}", with: "")
            .replacingOccurrences(of: "\u{202D}", with: "")
            .replacingOccurrences(of: "\u{202E}", with: "")
            .replacingOccurrences(of: "\u{2066}", with: "")
            .replacingOccurrences(of: "\u{2067}", with: "")
            .replacingOccurrences(of: "\u{2068}", with: "")
            .replacingOccurrences(of: "\u{2069}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !template.isEmpty else { throw PromptSnippetStoreError.emptyTemplate }
        guard template.count <= PromptSnippet.maxTemplateLength else { throw PromptSnippetStoreError.templateTooLong }
        if MacToolContractValidator.containsForbiddenScalar(title) || MacToolContractValidator.containsForbiddenScalar(template) {
            throw PromptSnippetStoreError.rejectedByHygiene("Forbidden control characters.")
        }

        let clean = PromptSnippet(
            id: snippet.id,
            trigger: trigger,
            title: String(title.prefix(PromptSnippet.maxTitleLength)),
            template: template
        )

        lock.lock()
        defer { lock.unlock() }
        if let idx = cached.firstIndex(where: { $0.id == clean.id || $0.trigger == clean.trigger }) {
            cached[idx] = clean
        } else {
            guard cached.count < PromptSnippet.maxCount else { throw PromptSnippetStoreError.limitReached }
            cached.append(clean)
            cached.sort { $0.trigger < $1.trigger }
        }
        saveToDiskLocked()
        return clean
    }

    public func delete(id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        cached.removeAll { $0.id == id }
        saveToDiskLocked()
    }

    private func saveToDiskLocked() {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(cached) else { return }
        try? data.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    private static func loadFromDisk(_ url: URL) -> [PromptSnippet] {
        guard let data = try? Data(contentsOf: url),
              let items = try? JSONDecoder().decode([PromptSnippet].self, from: data) else {
            return []
        }
        return items
    }
}

public enum SlashCommandMatch: Equatable, Sendable {
    case builtIn(BuiltInSlashCommand, argument: String)
    case snippet(PromptSnippet, expandedPrompt: String)
}

public struct SlashSuggestion: Identifiable, Equatable, Sendable {
    public let id: String
    public let trigger: String
    public let title: String
    public let isBuiltIn: Bool
    public let builtIn: BuiltInSlashCommand?
    public let snippet: PromptSnippet?
}

public enum SlashCommandParser {
    public static func parse(_ input: String, snippets: [PromptSnippet] = []) -> SlashCommandMatch? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }
        let body = String(trimmed.dropFirst())
        guard !body.isEmpty else { return nil }
        let parts = body.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
        guard let head = parts.first else { return nil }
        let cmd = String(head).lowercased()
        let arg = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""

        if let builtIn = BuiltInSlashCommand(rawValue: cmd) {
            return .builtIn(builtIn, argument: arg)
        }
        if let snippet = snippets.first(where: { $0.trigger == cmd }) {
            return .snippet(snippet, expandedPrompt: snippet.expanding(with: arg))
        }
        return nil
    }

    public static func suggestions(for input: String, snippets: [PromptSnippet] = []) -> [SlashSuggestion] {
        let trimmed = input.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("/"), !trimmed.contains(" ") else { return [] }
        let query = String(trimmed.dropFirst()).lowercased()
        var out: [SlashSuggestion] = []
        for cmd in BuiltInSlashCommand.allCases {
            if query.isEmpty || cmd.rawValue.hasPrefix(query) {
                out.append(SlashSuggestion(
                    id: "builtin-\(cmd.rawValue)",
                    trigger: cmd.trigger,
                    title: cmd.rawValue,
                    isBuiltIn: true,
                    builtIn: cmd,
                    snippet: nil
                ))
            }
        }
        for snippet in snippets {
            if query.isEmpty || snippet.trigger.hasPrefix(query) || snippet.title.lowercased().contains(query) {
                out.append(SlashSuggestion(
                    id: "snippet-\(snippet.id.uuidString)",
                    trigger: "/\(snippet.trigger)",
                    title: snippet.title,
                    isBuiltIn: false,
                    builtIn: nil,
                    snippet: snippet
                ))
            }
        }
        return Array(out.prefix(8))
    }
}
