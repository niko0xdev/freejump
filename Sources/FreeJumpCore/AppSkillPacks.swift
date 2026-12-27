import Foundation

public struct AppSkillPack: Identifiable, Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let id: String
    public let appName: String
    public let bundleIdentifiers: [String]
    public let aliases: [String]
    public let shortcuts: [String]
    public let playbook: String
    public let overrideBuiltIn: Bool
    public let author: String?
    public let domainPatterns: [String]

    public init(
        schemaVersion: Int = AppSkillPack.currentSchemaVersion,
        id: String,
        appName: String,
        bundleIdentifiers: [String] = [],
        aliases: [String] = [],
        shortcuts: [String] = [],
        playbook: String,
        overrideBuiltIn: Bool = false,
        author: String? = nil,
        domainPatterns: [String] = []
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.appName = appName
        self.bundleIdentifiers = bundleIdentifiers
        self.aliases = aliases
        self.shortcuts = shortcuts
        self.playbook = playbook
        self.overrideBuiltIn = overrideBuiltIn
        self.author = author
        self.domainPatterns = domainPatterns
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, appName, bundleIdentifiers, aliases, shortcuts, playbook, overrideBuiltIn, author, domainPatterns
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        self.id = try c.decode(String.self, forKey: .id)
        self.appName = try c.decode(String.self, forKey: .appName)
        self.bundleIdentifiers = (try? c.decode([String].self, forKey: .bundleIdentifiers)) ?? []
        self.aliases = (try? c.decode([String].self, forKey: .aliases)) ?? []
        self.shortcuts = (try? c.decode([String].self, forKey: .shortcuts)) ?? []
        self.playbook = try c.decode(String.self, forKey: .playbook)
        self.overrideBuiltIn = (try? c.decode(Bool.self, forKey: .overrideBuiltIn)) ?? false
        self.author = try? c.decodeIfPresent(String.self, forKey: .author)
        self.domainPatterns = (try? c.decode([String].self, forKey: .domainPatterns)) ?? []
    }

    public func asBuiltInSkill() -> BuiltInAppSkill {
        BuiltInAppSkill(
            id: id,
            appName: appName,
            bundleIdentifiers: bundleIdentifiers,
            aliases: aliases,
            shortcuts: shortcuts,
            fastPlaybook: playbook,
            domainPatterns: domainPatterns
        )
    }
}

public enum AppSkillPackValidationError: Error, Equatable, Sendable {
    case oversizeData(maxBytes: Int)
    case malformedJSON
    case unsupportedSchemaVersion(Int)
    case invalidID
    case invalidAppName
    case blockedApp
    case tooManyItems(field: String, maxCount: Int)
    case playbookTooLong(maxChars: Int)
    case emptyPlaybook
    case executableContentDetected
    case guardRejected(MemoryRejectionReason)
}

/// Validates community/user JSON skill packs so they contain strictly static,
/// bounded shortcut and playbook metadata — never code or executable content.
public enum AppSkillPackValidator {
    public static let maxPackBytes = 8192
    public static let maxPlaybookChars = 600
    public static let maxShortcuts = 12
    public static let maxAliases = 10
    public static let maxBundleIdentifiers = 5
    public static let maxIDLength = 48
    public static let maxShortcutLength = 120

    private static let executableMarkers: [String] = [
        "#!/", "osascript", "<script", "</script", "```sh", "```bash", "```zsh",
        "```python", "```js", "curl ", "wget ", "eval(", "exec(", "system(",
        "subprocess", "child_process", "rm -rf", "sudo "
    ]

    public static func validate(data: Data) throws -> AppSkillPack {
        guard data.count <= maxPackBytes else {
            throw AppSkillPackValidationError.oversizeData(maxBytes: maxPackBytes)
        }
        let decoder = JSONDecoder()
        guard let pack = try? decoder.decode(AppSkillPack.self, from: data) else {
            throw AppSkillPackValidationError.malformedJSON
        }
        return try validate(pack)
    }

    public static func validate(_ pack: AppSkillPack) throws -> AppSkillPack {
        guard pack.schemaVersion == AppSkillPack.currentSchemaVersion else {
            throw AppSkillPackValidationError.unsupportedSchemaVersion(pack.schemaVersion)
        }

        let cleanID = pack.id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanID.isEmpty,
              cleanID.count <= maxIDLength,
              cleanID.range(of: #"^[a-z0-9][a-z0-9_-]*$"#, options: .regularExpression) != nil else {
            throw AppSkillPackValidationError.invalidID
        }

        let cleanAppName = MemoryWriteGuard.stripControlAndBidi(pack.appName)
        guard !cleanAppName.isEmpty, cleanAppName.count <= MemoryWriteGuard.maxAppNameLength else {
            throw AppSkillPackValidationError.invalidAppName
        }

        if WindowScopeManager.isBlockedApp(bundleIdentifier: nil, appName: cleanAppName) {
            throw AppSkillPackValidationError.blockedApp
        }

        guard pack.bundleIdentifiers.count <= maxBundleIdentifiers else {
            throw AppSkillPackValidationError.tooManyItems(field: "bundleIdentifiers", maxCount: maxBundleIdentifiers)
        }
        var cleanBundles: [String] = []
        for rawBundle in pack.bundleIdentifiers {
            let b = MemoryWriteGuard.stripControlAndBidi(rawBundle).lowercased()
            guard !b.isEmpty else { continue }
            if WindowScopeManager.isBlockedApp(bundleIdentifier: b, appName: cleanAppName) {
                throw AppSkillPackValidationError.blockedApp
            }
            cleanBundles.append(b)
        }

        guard pack.aliases.count <= maxAliases else {
            throw AppSkillPackValidationError.tooManyItems(field: "aliases", maxCount: maxAliases)
        }
        let cleanAliases = pack.aliases
            .map { MemoryWriteGuard.stripControlAndBidi($0).lowercased() }
            .filter { !$0.isEmpty }

        guard pack.shortcuts.count <= maxShortcuts else {
            throw AppSkillPackValidationError.tooManyItems(field: "shortcuts", maxCount: maxShortcuts)
        }
        var cleanShortcuts: [String] = []
        for rawShortcut in pack.shortcuts {
            let s = MemoryWriteGuard.stripControlAndBidi(rawShortcut)
            guard !s.isEmpty else { continue }
            guard s.count <= maxShortcutLength else {
                throw AppSkillPackValidationError.guardRejected(.tooLong)
            }
            if containsExecutableContent(s) {
                throw AppSkillPackValidationError.executableContentDetected
            }
            if MemoryWriteGuard.containsPromptInjection(s) {
                throw AppSkillPackValidationError.guardRejected(.promptInjection)
            }
            // Extract leading combo (before optional " (label)") and validate via MemoryWriteGuard.
            let comboPart = s.components(separatedBy: " (").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? s
            let eval = MemoryWriteGuard.evaluateStatic(
                scope: .app,
                appName: cleanAppName,
                bundleIdentifier: cleanBundles.first,
                kind: .shortcut,
                text: comboPart
            )
            if let reason = eval.rejectionReason {
                throw AppSkillPackValidationError.guardRejected(reason)
            }
            cleanShortcuts.append(s)
        }

        let cleanPlaybook = MemoryWriteGuard.stripControlAndBidi(pack.playbook)
        guard !cleanPlaybook.isEmpty else {
            throw AppSkillPackValidationError.emptyPlaybook
        }
        guard cleanPlaybook.count <= maxPlaybookChars else {
            throw AppSkillPackValidationError.playbookTooLong(maxChars: maxPlaybookChars)
        }
        if containsExecutableContent(cleanPlaybook) {
            throw AppSkillPackValidationError.executableContentDetected
        }
        if MemoryWriteGuard.containsPromptInjection(cleanPlaybook) {
            throw AppSkillPackValidationError.guardRejected(.promptInjection)
        }

        // Run each sentence/chunk through MemoryWriteGuard secret detection & redaction.
        let lowerPlaybook = cleanPlaybook.lowercased()
        let secretCheck = MemoryWriteGuard.evaluateStatic(
            scope: .app,
            appName: cleanAppName,
            bundleIdentifier: cleanBundles.first,
            kind: .tip,
            text: String(cleanPlaybook.prefix(MemoryWriteGuard.maxTextLength))
        )
        if secretCheck.rejectionReason == .secretDetected || secretCheck.rejectionReason == .promptInjection {
            throw AppSkillPackValidationError.guardRejected(secretCheck.rejectionReason!)
        }
        for marker in ["sk-", "sk_", "ghp_", "xoxb-", "api_key", "password", "private key", "begin rsa"] {
            if lowerPlaybook.contains(marker) {
                throw AppSkillPackValidationError.guardRejected(.secretDetected)
            }
        }

        let cleanAuthor = pack.author.map { String(MemoryWriteGuard.stripControlAndBidi($0).prefix(64)) }
        let sanitized = AppSkillPack(
            schemaVersion: AppSkillPack.currentSchemaVersion,
            id: cleanID,
            appName: cleanAppName,
            bundleIdentifiers: cleanBundles,
            aliases: cleanAliases,
            shortcuts: cleanShortcuts,
            playbook: cleanPlaybook,
            overrideBuiltIn: pack.overrideBuiltIn,
            author: cleanAuthor?.isEmpty == true ? nil : cleanAuthor
        )
        return sanitized
    }

    private static func containsExecutableContent(_ text: String) -> Bool {
        let lower = text.lowercased()
        return executableMarkers.contains { lower.contains($0) }
    }
}

/// Manages validated static skill packs stored under
/// `~/Library/Application Support/FreeJump/skills/`.
public actor AppSkillPackStore {
    public static let shared = AppSkillPackStore()

    public let directoryURL: URL

    public init(directoryURL: URL? = nil) {
        if let directoryURL {
            self.directoryURL = directoryURL
        } else {
            let baseDir: URL = {
                if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
                    return appSupport.appendingPathComponent("FreeJump", isDirectory: true)
                }
                return URL(fileURLWithPath: NSHomeDirectory())
                    .appendingPathComponent("Library/Application Support/FreeJump", isDirectory: true)
            }()
            self.directoryURL = baseDir.appendingPathComponent("skills", isDirectory: true)
        }
    }

    public func ensureDirectory() throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    }

    public func listPacks() -> [AppSkillPack] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var packs: [AppSkillPack] = []
        for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where url.pathExtension.lowercased() == "json" {
            guard let data = try? Data(contentsOf: url),
                  let validated = try? AppSkillPackValidator.validate(data: data) else {
                continue
            }
            packs.append(validated)
        }
        return packs
    }

    public func savePack(_ pack: AppSkillPack) throws -> AppSkillPack {
        let validated = try AppSkillPackValidator.validate(pack)
        try ensureDirectory()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(validated)
        guard data.count <= AppSkillPackValidator.maxPackBytes else {
            throw AppSkillPackValidationError.oversizeData(maxBytes: AppSkillPackValidator.maxPackBytes)
        }
        let targetURL = directoryURL.appendingPathComponent("\(validated.id).json")
        try data.write(to: targetURL, options: .atomic)
        return validated
    }

    public func importPack(data: Data) throws -> AppSkillPack {
        let validated = try AppSkillPackValidator.validate(data: data)
        return try savePack(validated)
    }

    public func exportPack(id: String) throws -> Data {
        let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let targetURL = directoryURL.appendingPathComponent("\(cleanID).json")
        let data = try Data(contentsOf: targetURL)
        let validated = try AppSkillPackValidator.validate(data: data)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(validated)
    }

    public func deletePack(id: String) throws {
        let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard cleanID.range(of: #"^[a-z0-9][a-z0-9_-]*$"#, options: .regularExpression) != nil else {
            throw AppSkillPackValidationError.invalidID
        }
        let targetURL = directoryURL.appendingPathComponent("\(cleanID).json")
        if FileManager.default.fileExists(atPath: targetURL.path) {
            try FileManager.default.removeItem(at: targetURL)
        }
    }

    /// Promotes learned memory entries for an app into a reusable static skill pack.
    public func promoteToSkill(
        appName: String,
        bundleIdentifier: String?,
        entries: [MemoryEntry],
        overrideBuiltIn: Bool = false
    ) throws -> AppSkillPack {
        let slug = appName.lowercased()
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let packID = String((slug.isEmpty ? "app-skill" : slug).prefix(AppSkillPackValidator.maxIDLength))

        let shortcuts = Array(entries.filter { $0.kind == .shortcut }.map(\.text).prefix(AppSkillPackValidator.maxShortcuts))
        let tips = entries.filter { $0.kind == .tip || $0.kind == .fact }.map(\.text)
        let rawPlaybook = tips.isEmpty ? "Use verified shortcuts and read visible window text first." : tips.joined(separator: " ")
        let boundedPlaybook = String(rawPlaybook.prefix(AppSkillPackValidator.maxPlaybookChars))

        let pack = AppSkillPack(
            id: packID,
            appName: appName,
            bundleIdentifiers: bundleIdentifier.map { [$0] } ?? [],
            aliases: [appName.lowercased()],
            shortcuts: shortcuts,
            playbook: boundedPlaybook,
            overrideBuiltIn: overrideBuiltIn,
            author: "user"
        )
        return try savePack(pack)
    }
}
