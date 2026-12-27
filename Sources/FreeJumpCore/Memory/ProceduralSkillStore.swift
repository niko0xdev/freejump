import Darwin
import Foundation

public enum ProceduralSkillStatus: String, Codable, CaseIterable, Sendable {
    case active
    case pending
    case disabled
}

public enum ProceduralSkillSource: String, Codable, CaseIterable, Sendable {
    case distilled
    case user
    case refined
}

public enum ProceduralSkillValidationError: Error, Equatable, Sendable {
    case oversizeFile(maxBytes: Int)
    case invalidID
    case emptyName
    case emptyBody
    case bodyTooLong(maxChars: Int)
    case blockedApp
    case executableContentDetected
    case promptInjection
    case secretDetected
    case notFound
}

/// Hermes-compatible Markdown procedural skill with YAML frontmatter.
/// Stored as human-readable `.md` files under `~/Library/Application Support/FreeJump/procedural-skills/`.
public struct ProceduralSkill: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var name: String
    public var description: String
    public var triggers: [String]
    public var apps: [String]
    public var stepsMarkdown: String
    public var status: ProceduralSkillStatus
    public var source: ProceduralSkillSource
    public var useCount: Int
    public var successCount: Int
    public var failureCount: Int
    public var version: Int
    public var updatedAt: Date

    public init(
        id: String,
        name: String,
        description: String,
        triggers: [String] = [],
        apps: [String] = [],
        stepsMarkdown: String,
        status: ProceduralSkillStatus = .active,
        source: ProceduralSkillSource = .distilled,
        useCount: Int = 0,
        successCount: Int = 0,
        failureCount: Int = 0,
        version: Int = 1,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.triggers = triggers
        self.apps = apps
        self.stepsMarkdown = stepsMarkdown
        self.status = status
        self.source = source
        self.useCount = max(0, useCount)
        self.successCount = max(0, successCount)
        self.failureCount = max(0, failureCount)
        self.version = max(1, version)
        self.updatedAt = updatedAt
    }

    public func compactOneLineSteps(maxChars: Int = 320) -> String {
        let collapsed = stepsMarkdown
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            .joined(separator: " | ")
        return String(collapsed.prefix(maxChars))
    }

    public func toMarkdown() -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let triggersCSV = triggers.map { Self.escapeYAMLInline($0) }.joined(separator: ", ")
        let appsCSV = apps.map { Self.escapeYAMLInline($0) }.joined(separator: ", ")
        var lines: [String] = [
            "---",
            "id: \(Self.escapeYAMLInline(id))",
            "name: \(Self.escapeYAMLInline(name))",
            "description: \(Self.escapeYAMLInline(description))",
            "triggers: [\(triggersCSV)]",
            "apps: [\(appsCSV)]",
            "status: \(status.rawValue)",
            "source: \(source.rawValue)",
            "use_count: \(useCount)",
            "success_count: \(successCount)",
            "failure_count: \(failureCount)",
            "version: \(version)",
            "updated_at: \(iso.string(from: updatedAt))",
            "---",
            ""
        ]
        lines.append(stepsMarkdown.trimmingCharacters(in: .whitespacesAndNewlines))
        lines.append("")
        return lines.joined(separator: "\n")
    }

    public static func parse(markdown: String, fallbackID: String? = nil) -> ProceduralSkill? {
        let normalized = markdown.replacingOccurrences(of: "\r\n", with: "\n")
        guard normalized.hasPrefix("---\n") else { return nil }
        let afterStart = normalized.dropFirst(4)
        guard let endRange = afterStart.range(of: "\n---\n") ?? afterStart.range(of: "\n---") else {
            return nil
        }
        let header = String(afterStart[..<endRange.lowerBound])
        let body = String(afterStart[endRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }

        var fields: [String: String] = [:]
        for rawLine in header.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(rawLine)
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            fields[key] = val
        }

        let id = Self.unescapeYAMLInline(fields["id"] ?? fallbackID ?? "").lowercased()
        let name = Self.unescapeYAMLInline(fields["name"] ?? "")
        guard !id.isEmpty, !name.isEmpty else { return nil }

        let desc = Self.unescapeYAMLInline(fields["description"] ?? "")
        let triggers = Self.parseYAMLList(fields["triggers"] ?? "")
        let apps = Self.parseYAMLList(fields["apps"] ?? "")
        let status = ProceduralSkillStatus(rawValue: Self.unescapeYAMLInline(fields["status"] ?? "active").lowercased()) ?? .active
        let source = ProceduralSkillSource(rawValue: Self.unescapeYAMLInline(fields["source"] ?? "distilled").lowercased()) ?? .distilled
        let useCount = Int(fields["use_count"] ?? "0") ?? 0
        let successCount = Int(fields["success_count"] ?? "0") ?? 0
        let failureCount = Int(fields["failure_count"] ?? "0") ?? 0
        let version = max(1, Int(fields["version"] ?? "1") ?? 1)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let updatedAt = iso.date(from: Self.unescapeYAMLInline(fields["updated_at"] ?? "")) ?? Date()

        return ProceduralSkill(
            id: id,
            name: name,
            description: desc,
            triggers: triggers,
            apps: apps,
            stepsMarkdown: body,
            status: status,
            source: source,
            useCount: useCount,
            successCount: successCount,
            failureCount: failureCount,
            version: version,
            updatedAt: updatedAt
        )
    }

    public static func slugify(_ raw: String) -> String {
        let folded = raw
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .replacingOccurrences(of: "đ", with: "d")
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return String((folded.isEmpty ? "skill" : folded).prefix(48))
    }

    private static func escapeYAMLInline(_ raw: String) -> String {
        let clean = MemoryWriteGuard.stripControlAndBidi(raw)
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")
        return "\"\(clean)\""
    }

    private static func unescapeYAMLInline(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("\"") && s.hasSuffix("\"") && s.count >= 2 {
            s = String(s.dropFirst().dropLast())
            s = s.replacingOccurrences(of: "\\\"", with: "\"")
                 .replacingOccurrences(of: "\\\\", with: "\\")
        } else if s.hasPrefix("'") && s.hasSuffix("'") && s.count >= 2 {
            s = String(s.dropFirst().dropLast())
        }
        return s
    }

    private static func parseYAMLList(_ raw: String) -> [String] {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("[") && trimmed.hasSuffix("]") else {
            return trimmed.isEmpty ? [] : [unescapeYAMLInline(trimmed)]
        }
        trimmed = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }
        var items: [String] = []
        var current = ""
        var inQuote = false
        var escaped = false
        for ch in trimmed {
            if escaped {
                current.append(ch)
                escaped = false
            } else if ch == "\\" && inQuote {
                current.append(ch)
                escaped = true
            } else if ch == "\"" {
                inQuote.toggle()
                current.append(ch)
            } else if ch == "," && !inQuote {
                let item = unescapeYAMLInline(current)
                if !item.isEmpty { items.append(item) }
                current = ""
            } else {
                current.append(ch)
            }
        }
        let last = unescapeYAMLInline(current)
        if !last.isEmpty { items.append(last) }
        return items
    }
}

public enum ProceduralSkillValidator {
    public static let maxFileBytes = 6144
    public static let maxBodyChars = 1600
    public static let maxNameChars = 80
    public static let maxDescriptionChars = 200
    public static let maxTriggers = 12
    public static let maxApps = 8

    private static let executableMarkers: [String] = [
        "#!/", "osascript", "rm -rf", "sudo ", "curl ", "wget ",
        "bash -c", "zsh -c", "sh -c", "<script", "</script",
        "eval(", "exec(", "system(", "subprocess", "child_process"
    ]

    private static let secretMarkers: [String] = [
        "sk-", "sk_", "ghp_", "gho_", "xoxb-", "xoxp-", "password", "passwd",
        "passphrase", "passcode", "pass_word", "pass-word",
        "pass_phrase", "pass-phrase", "pass_code", "pass-code",
        "api_key", "apikey", "private key", "begin rsa", "begin private key",
        "mật khẩu", "mat khau", "bearer "
    ]

    public static func validate(_ skill: ProceduralSkill) throws -> ProceduralSkill {
        let cleanID = skill.id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanID.isEmpty,
              cleanID.count <= 48,
              cleanID.range(of: #"^[a-z0-9][a-z0-9_-]*$"#, options: .regularExpression) != nil else {
            throw ProceduralSkillValidationError.invalidID
        }
        let cleanName = String(MemoryWriteGuard.stripControlAndBidi(skill.name).prefix(maxNameChars))
        guard !cleanName.isEmpty else {
            throw ProceduralSkillValidationError.emptyName
        }
        let cleanDesc = String(MemoryWriteGuard.stripControlAndBidi(skill.description).prefix(maxDescriptionChars))
        let cleanBody = skill.stepsMarkdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { MemoryWriteGuard.stripControlAndBidi(String($0)) }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanBody.isEmpty else {
            throw ProceduralSkillValidationError.emptyBody
        }
        guard cleanBody.count <= maxBodyChars else {
            throw ProceduralSkillValidationError.bodyTooLong(maxChars: maxBodyChars)
        }

        let cleanTriggers = Array(Set(
            skill.triggers
                .map { MemoryWriteGuard.stripControlAndBidi($0).lowercased() }
                .filter { !$0.isEmpty && $0.count <= 60 }
        )).sorted().prefix(maxTriggers)

        let cleanApps = Array(Set(
            skill.apps
                .map { MemoryWriteGuard.stripControlAndBidi($0) }
                .filter { !$0.isEmpty && !SharedMemoryStore.excludedFrequentAppKeys.contains($0.lowercased()) }
        )).sorted().prefix(maxApps)

        for app in cleanApps where WindowScopeManager.isBlockedApp(bundleIdentifier: nil, appName: app) {
            throw ProceduralSkillValidationError.blockedApp
        }

        let allStrings = [cleanName, cleanDesc, cleanBody] + Array(cleanTriggers)
        for text in allStrings {
            let lower = text.lowercased()
            if executableMarkers.contains(where: { lower.contains($0) }) {
                throw ProceduralSkillValidationError.executableContentDetected
            }
            if MemoryWriteGuard.containsPromptInjection(text) {
                throw ProceduralSkillValidationError.promptInjection
            }
            if secretMarkers.contains(where: { lower.contains($0) }) {
                throw ProceduralSkillValidationError.secretDetected
            }
        }

        let sanitized = ProceduralSkill(
            id: cleanID,
            name: SecretRedactor.redactPatterns(cleanName),
            description: SecretRedactor.redactPatterns(cleanDesc),
            triggers: Array(cleanTriggers),
            apps: Array(cleanApps),
            stepsMarkdown: SecretRedactor.redactPatterns(cleanBody),
            status: skill.status,
            source: skill.source,
            useCount: skill.useCount,
            successCount: skill.successCount,
            failureCount: skill.failureCount,
            version: skill.version,
            updatedAt: skill.updatedAt
        )
        let bytes = sanitized.toMarkdown().utf8.count
        guard bytes <= maxFileBytes else {
            throw ProceduralSkillValidationError.oversizeFile(maxBytes: maxFileBytes)
        }
        return sanitized
    }
}

/// Manages Hermes-compatible Markdown procedural skills stored under
/// `~/Library/Application Support/FreeJump/procedural-skills/` (`0600`).
/// Supports progressive disclosure (`buildCompactIndex`), semantic matching, pending review queue, and outcome refinement.
public actor ProceduralSkillStore {
    public static let shared = ProceduralSkillStore()

    public let directoryURL: URL
    public var pendingDirectoryURL: URL {
        directoryURL.appendingPathComponent("pending", isDirectory: true)
    }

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
            self.directoryURL = baseDir.appendingPathComponent("procedural-skills", isDirectory: true)
        }
    }

    public static func storeForMemoryStore(_ store: SharedMemoryStore) -> ProceduralSkillStore {
        if store === SharedMemoryStore.shared {
            return .shared
        }
        let dir = store.databaseURL.deletingLastPathComponent().appendingPathComponent("procedural-skills", isDirectory: true)
        return ProceduralSkillStore(directoryURL: dir)
    }

    public func ensureDirectories() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: pendingDirectoryURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        _ = chmod(directoryURL.path, 0o700)
        _ = chmod(pendingDirectoryURL.path, 0o700)
    }

    private func fileURL(id: String, pending: Bool) -> URL {
        let folder = pending ? pendingDirectoryURL : directoryURL
        return folder.appendingPathComponent("\(id).md")
    }

    public func listSkills(status: ProceduralSkillStatus? = nil) -> [ProceduralSkill] {
        var collected: [ProceduralSkill] = []
        collected.append(contentsOf: readDirectory(directoryURL, fallbackStatus: .active))
        collected.append(contentsOf: readDirectory(pendingDirectoryURL, fallbackStatus: .pending))

        let filtered = status.map { wanted in collected.filter { $0.status == wanted } } ?? collected
        return filtered.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.id < rhs.id
        }
    }

    public func loadSkill(id: String) -> ProceduralSkill? {
        let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard cleanID.range(of: #"^[a-z0-9][a-z0-9_-]*$"#, options: .regularExpression) != nil else {
            return nil
        }
        for pending in [false, true] {
            let url = fileURL(id: cleanID, pending: pending)
            if let data = try? Data(contentsOf: url),
               data.count <= ProceduralSkillValidator.maxFileBytes,
               let text = String(data: data, encoding: .utf8),
               let parsed = ProceduralSkill.parse(markdown: text, fallbackID: cleanID),
               let validated = try? ProceduralSkillValidator.validate(parsed) {
                return validated
            }
        }
        return nil
    }

    @discardableResult
    public func saveSkill(_ skill: ProceduralSkill) throws -> ProceduralSkill {
        let validated = try ProceduralSkillValidator.validate(skill)
        try ensureDirectories()
        let isPending = (validated.status == .pending)
        let targetURL = fileURL(id: validated.id, pending: isPending)
        let oppositeURL = fileURL(id: validated.id, pending: !isPending)
        let data = Data(validated.toMarkdown().utf8)
        try data.write(to: targetURL, options: .atomic)
        _ = chmod(targetURL.path, 0o600)
        if FileManager.default.fileExists(atPath: oppositeURL.path) {
            try? FileManager.default.removeItem(at: oppositeURL)
        }
        return validated
    }

    @discardableResult
    public func approvePendingSkill(id: String, now: Date = Date()) throws -> ProceduralSkill {
        guard var skill = loadSkill(id: id) else {
            throw ProceduralSkillValidationError.notFound
        }
        skill.status = .active
        skill.updatedAt = now
        return try saveSkill(skill)
    }

    public func rejectPendingSkill(id: String) throws {
        try deleteSkill(id: id)
    }

    @discardableResult
    public func setStatus(id: String, status: ProceduralSkillStatus, now: Date = Date()) throws -> ProceduralSkill {
        guard var skill = loadSkill(id: id) else {
            throw ProceduralSkillValidationError.notFound
        }
        skill.status = status
        skill.updatedAt = now
        return try saveSkill(skill)
    }

    public func deleteSkill(id: String) throws {
        let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard cleanID.range(of: #"^[a-z0-9][a-z0-9_-]*$"#, options: .regularExpression) != nil else {
            throw ProceduralSkillValidationError.invalidID
        }
        let fm = FileManager.default
        for pending in [false, true] {
            let url = fileURL(id: cleanID, pending: pending)
            if fm.fileExists(atPath: url.path) {
                try fm.removeItem(at: url)
            }
        }
    }

    public func forgetAll() throws {
        let fm = FileManager.default
        for dir in [directoryURL, pendingDirectoryURL] {
            guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for url in urls where url.pathExtension.lowercased() == "md" {
                try? fm.removeItem(at: url)
            }
        }
    }

    /// Progressive Disclosure catalog: compact one-line index of active skills.
    public func buildCompactIndex(maxBytes: Int = 360) -> String {
        let active = listSkills(status: .active)
        guard !active.isEmpty else { return "" }
        var lines: [String] = []
        var used = 0
        for skill in active {
            let shortDesc = String(skill.description.prefix(64))
            let line = "skill:\(skill.id) (\(skill.name)\(shortDesc.isEmpty ? "" : ": \(shortDesc)"))"
            let added = (lines.isEmpty ? 0 : 2) + line.utf8.count
            if used + added > maxBytes { break }
            lines.append(line)
            used += added
        }
        return lines.joined(separator: "; ")
    }

    /// Returns the single best-matching active procedural skill when relevance score >= 2.0.
    public func matchRelevantSkill(forPrompt prompt: String, activeAppName: String? = nil) -> ProceduralSkill? {
        let foldedPrompt = Self.foldForMatching(prompt)
        guard !foldedPrompt.isEmpty else { return nil }
        let promptTokens = Set(Self.tokenize(foldedPrompt))
        let foldedApp = activeAppName.map(Self.foldForMatching) ?? ""

        var best: (skill: ProceduralSkill, score: Double)?
        for skill in listSkills(status: .active) {
            var score = 0.0
            for trigger in skill.triggers {
                let ft = Self.foldForMatching(trigger)
                guard !ft.isEmpty else { continue }
                if foldedPrompt.contains(ft) {
                    score += ft.contains(" ") ? 3.0 : 2.0
                } else {
                    let tToks = Self.tokenize(ft)
                    let overlap = tToks.filter { promptTokens.contains($0) }.count
                    if overlap > 0 {
                        score += Double(overlap) * 1.0
                    }
                }
            }
            let nameTokens = Set(Self.tokenize(Self.foldForMatching(skill.name)))
            let nameOverlap = nameTokens.intersection(promptTokens).count
            score += Double(nameOverlap) * 0.8
            if !foldedApp.isEmpty && skill.apps.contains(where: { Self.foldForMatching($0) == foldedApp }) {
                score += 0.6
            }
            // Small boost for proven reliable skills.
            if skill.successCount > 0 {
                score += min(0.4, Double(skill.successCount) * 0.1)
            }
            if score >= 2.0 {
                if let current = best {
                    if score > current.score || (score == current.score && skill.updatedAt > current.skill.updatedAt) {
                        best = (skill, score)
                    }
                } else {
                    best = (skill, score)
                }
            }
        }
        return best?.skill
    }

    @discardableResult
    public func recordExecutionOutcome(
        id: String,
        succeeded: Bool,
        refinementNote: String? = nil,
        now: Date = Date()
    ) throws -> ProceduralSkill? {
        guard var skill = loadSkill(id: id) else { return nil }
        skill.useCount += 1
        if succeeded {
            skill.successCount += 1
        } else {
            skill.failureCount += 1
        }
        if let rawNote = refinementNote?.trimmingCharacters(in: .whitespacesAndNewlines), !rawNote.isEmpty {
            let safeNote = String(MemoryWriteGuard.stripControlAndBidi(SecretRedactor.redactPatterns(rawNote)).prefix(160))
            if !safeNote.isEmpty && !skill.stepsMarkdown.lowercased().contains(safeNote.lowercased()) {
                let header = "## Learned Notes"
                let candidateBody: String
                if skill.stepsMarkdown.contains(header) {
                    candidateBody = skill.stepsMarkdown + "\n- " + safeNote
                } else {
                    candidateBody = skill.stepsMarkdown + "\n\n\(header)\n- " + safeNote
                }
                if candidateBody.count <= ProceduralSkillValidator.maxBodyChars {
                    skill.stepsMarkdown = candidateBody
                    skill.version += 1
                    skill.source = .refined
                }
            }
        }
        skill.updatedAt = now
        return try saveSkill(skill)
    }

    private func readDirectory(_ dir: URL, fallbackStatus: ProceduralSkillStatus) -> [ProceduralSkill] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var out: [ProceduralSkill] = []
        for url in urls where url.pathExtension.lowercased() == "md" {
            guard let data = try? Data(contentsOf: url),
                  data.count <= ProceduralSkillValidator.maxFileBytes,
                  let text = String(data: data, encoding: .utf8) else {
                continue
            }
            let stem = url.deletingPathExtension().lastPathComponent
            guard var skill = ProceduralSkill.parse(markdown: text, fallbackID: stem) else {
                continue
            }
            if fallbackStatus == .pending {
                skill.status = .pending
            }
            if let validated = try? ProceduralSkillValidator.validate(skill) {
                out.append(validated)
            }
        }
        return out
    }

    private static func foldForMatching(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .replacingOccurrences(of: "đ", with: "d")
            .replacingOccurrences(of: #"[^a-z0-9\s]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func tokenize(_ folded: String) -> [String] {
        folded.split(separator: " ")
            .map(String.init)
            .filter { $0.count >= 2 }
    }
}
