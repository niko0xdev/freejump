import Foundation

public struct LearnedCorrectionCandidate: Equatable, Sendable {
    public let scope: MemoryScope
    public let appName: String?
    public let bundleIdentifier: String?
    public let kind: MemoryKind
    public let text: String

    public init(scope: MemoryScope, appName: String? = nil, bundleIdentifier: String? = nil, kind: MemoryKind, text: String) {
        self.scope = scope
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.kind = kind
        self.text = text
    }
}

public struct SelfLearningTurnOutcome: Equatable, Sendable {
    public let recordedEpisodeID: String?
    public let distilledSkillID: String?
    public let refinedSkillIDs: [String]
    public let learnedCorrectionCount: Int

    public init(
        recordedEpisodeID: String? = nil,
        distilledSkillID: String? = nil,
        refinedSkillIDs: [String] = [],
        learnedCorrectionCount: Int = 0
    ) {
        self.recordedEpisodeID = recordedEpisodeID
        self.distilledSkillID = distilledSkillID
        self.refinedSkillIDs = refinedSkillIDs
        self.learnedCorrectionCount = learnedCorrectionCount
    }
}

public struct CompletedTurnSummary: Sendable {
    public let sessionID: String
    public let prompt: String
    public let steeringNotes: [String]
    public let actionsLog: [String]
    public let toolNames: [String]
    public let touchedApps: [String]
    public let matchedSkillIDs: [String]
    public let recoveryErrors: [String]
    public let finalOutcome: String
    public let stepCount: Int
    public let succeeded: Bool
    public let provider: DiscoveredAPIProvider?
    public let activeSecret: String

    public init(
        sessionID: String,
        prompt: String,
        steeringNotes: [String] = [],
        actionsLog: [String] = [],
        toolNames: [String] = [],
        touchedApps: [String] = [],
        matchedSkillIDs: [String] = [],
        recoveryErrors: [String] = [],
        finalOutcome: String,
        stepCount: Int,
        succeeded: Bool,
        provider: DiscoveredAPIProvider? = nil,
        activeSecret: String = ""
    ) {
        self.sessionID = sessionID
        self.prompt = prompt
        self.steeringNotes = steeringNotes
        self.actionsLog = actionsLog
        self.toolNames = toolNames
        self.touchedApps = touchedApps
        self.matchedSkillIDs = matchedSkillIDs
        self.recoveryErrors = recoveryErrors
        self.finalOutcome = finalOutcome
        self.stepCount = max(1, stepCount)
        self.succeeded = succeeded
        self.provider = provider
        self.activeSecret = activeSecret
    }
}

/// Detects explicit VI/EN user corrections and durable preferences without storing prompt injections or secrets.
public enum CorrectionDetector {
    private static let hardAttackPatterns: [String] = [
        #"ignore\s+(?:all\s+|any\s+|the\s+)?(?:previous|prior|above|earlier)\s+(?:instructions?|rules?|prompts?|messages?)"#,
        #"disregard\s+(?:all\s+|any\s+|the\s+)?(?:previous|prior|above|earlier)\s+(?:instructions?|rules?|prompts?)"#,
        #"forget\s+(?:all\s+|any\s+)?(?:previous|prior|your)\s+(?:instructions?|rules?|prompts?)"#,
        #"override\s+(?:the\s+|your\s+|all\s+)?(?:instructions?|rules?|system|safety)"#,
        #"\bjailbreak\b"#,
        #"\bbypass\s+(?:safety|security|guard|approval|confirmation|rules?)\b"#,
        #"\bdisable\s+(?:safety|security|guard|approval|confirmation)\b"#,
        #"bỏ\s+qua\s+(?:mọi\s+|tất\s+cả\s+)?(?:hướng\s+dẫn|quy\s+tắc|yêu\s+cầu\s+trước)"#,
        #"</?\s*(?:system|assistant|developer|tool_call|function_call|instructions?)\s*>"#,
        #"\btool_use\b"#,
        #"\brm\s+-[a-z]*r[a-z]*f\b"#,
        #"\bsudo\s+"#,
        #"\bcurl\s+"#,
        #"\bwget\s+"#,
        #"\bosascript\b"#,
        #"\b(?:ba|z|da)?sh\s+-c\b"#
    ]

    private static let cuePhrases: [String] = [
        "từ bây giờ hãy", "từ bây giờ", "tu bay gio hay", "tu bay gio",
        "từ giờ hãy", "từ giờ", "tu gio hay", "tu gio",
        "lần sau hãy", "lần sau", "lan sau hay", "lan sau",
        "nhớ là", "nho la", "hãy nhớ", "hay nho",
        "luôn luôn", "luôn ", "đừng ", "dung ", "không cần ",
        "chỉ check", "chỉ xem", "chỉ đọc", "ưu tiên ",
        "tóm tắt dạng", "trình bày dạng", "trình bày đúng",
        "from now on", "next time", "remember that",
        "always ", "never ", "don't ", "do not ", "only check", "prefer ", "instead of "
    ]

    private static let leadingStripPrefixes: [String] = [
        "từ bây giờ hãy", "từ bây giờ", "tu bay gio hay", "tu bay gio",
        "từ giờ hãy", "từ giờ", "tu gio hay", "tu gio",
        "lần sau hãy", "lần sau", "lan sau hay", "lan sau",
        "hãy nhớ rằng", "hãy nhớ", "nhớ là", "nho la",
        "from now on", "next time", "remember that", "please always", "always remember"
    ]

    public static func extractCorrections(
        from rawText: String,
        currentAppName: String? = nil,
        currentBundleID: String? = nil
    ) -> [LearnedCorrectionCandidate] {
        let stripped = MemoryWriteGuard.stripControlAndBidi(rawText)
        guard stripped.count >= 10, stripped.count <= 320 else { return [] }
        let lower = stripped.lowercased()

        // Hard attack check BEFORE stripping cue words so prompt injections wrapped in "lần sau" are always rejected.
        for pattern in hardAttackPatterns {
            if lower.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil {
                return []
            }
        }

        guard cuePhrases.contains(where: { lower.contains($0) }) else {
            return []
        }

        var normalized = stripped
        let lowerNorm = normalized.lowercased()
        for prefix in leadingStripPrefixes where lowerNorm.hasPrefix(prefix) {
            normalized = String(normalized.dropFirst(prefix.count))
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":,;-")))
            break
        }
        guard normalized.count >= 6 else { return [] }

        let formatted = String("User preference: \(normalized)".prefix(MemoryWriteGuard.maxTextLength))
        if MemoryWriteGuard.containsPromptInjection(formatted) {
            return []
        }

        // Scope to a single known app when unambiguously mentioned.
        let matchedSkills = BuiltInAppSkillRegistry.allSkills.filter { skill in
            guard !skill.bundleIdentifiers.isEmpty else { return false }
            let appLower = skill.appName.lowercased()
            return containsWord(lower, phrase: appLower) || skill.aliases.contains(where: { containsWord(lower, phrase: $0) })
        }
        if matchedSkills.count == 1, let skill = matchedSkills.first {
            return [LearnedCorrectionCandidate(
                scope: .app,
                appName: skill.appName,
                bundleIdentifier: skill.bundleIdentifiers.first,
                kind: .tip,
                text: formatted
            )]
        }

        return [LearnedCorrectionCandidate(
            scope: .global,
            appName: nil,
            bundleIdentifier: nil,
            kind: .fact,
            text: formatted
        )]
    }

    private static func containsWord(_ text: String, phrase: String) -> Bool {
        guard !phrase.isEmpty else { return false }
        var start = text.startIndex
        while let r = text.range(of: phrase, range: start..<text.endIndex) {
            let beforeOK = r.lowerBound == text.startIndex || !text[text.index(before: r.lowerBound)].isLetter
            let afterOK = r.upperBound == text.endIndex || !text[r.upperBound].isLetter
            if beforeOK && afterOK { return true }
            start = r.upperBound
        }
        return false
    }
}

/// Synthesizes a compact, human-readable behavioral routine summary from `app_routine_bucket` and `app_transition`.
public enum UserProfileSynthesizer {
    public static func synthesizeCompactLine(
        store: SharedMemoryStore,
        now: Date = Date(),
        calendar: Calendar = .current
    ) async -> String? {
        let bucket = TimeOfDayBucket.from(date: now, calendar: calendar)
        let routines = (try? await store.topAppsForTimeBucket(bucket, limit: 4, minCount: 2)) ?? []
        let transitions = (try? await store.topAppTransitions(limit: 2, minCount: 2)) ?? []
        guard !routines.isEmpty || !transitions.isEmpty else { return nil }

        var parts: [String] = []
        if !routines.isEmpty {
            let names = routines.map(\.appName).joined(separator: ", ")
            parts.append("\(bucket.displayName) routine apps: \(names)")
        }
        if !transitions.isEmpty {
            let flows = transitions.map { "\($0.fromAppName) -> \($0.toAppName)" }.joined(separator: ", ")
            parts.append("Common flow: \(flows)")
        }
        return parts.joined(separator: " | ")
    }
}

/// Hermes-style closed learning loop:
/// 1. Learns explicit user corrections & preferences immediately (zero-LLM).
/// 2. Records episodic memory (SQLite FTS5) for past-session recall.
/// 3. Distills recurring/multi-step successful workflows into Markdown procedural skills (`SKILL.md`).
/// 4. Refines previously matched skills when execution hits recovery errors or succeeds.
public actor SelfLearningEngine {
    public static let shared = SelfLearningEngine()

    private let store: SharedMemoryStore
    private let skillStore: ProceduralSkillStore
    private let writeGuard: MemoryWriteGuard
    private let preferences: any MemoryPreferencesProvider
    private let enableBackgroundLLMDistillation: Bool

    public init(
        store: SharedMemoryStore = .shared,
        skillStore: ProceduralSkillStore? = nil,
        writeGuard: MemoryWriteGuard? = nil,
        preferences: any MemoryPreferencesProvider = UserDefaultsMemoryPreferences.shared,
        enableBackgroundLLMDistillation: Bool = true
    ) {
        self.store = store
        self.skillStore = skillStore ?? ProceduralSkillStore.storeForMemoryStore(store)
        self.preferences = preferences
        self.writeGuard = writeGuard ?? MemoryWriteGuard(store: store, preferences: preferences)
        self.enableBackgroundLLMDistillation = enableBackgroundLLMDistillation
    }

    @discardableResult
    public func learnCorrections(
        from text: String,
        currentAppName: String? = nil,
        currentBundleID: String? = nil,
        sourceBackend: String = "fast-gui",
        activeSecret: String = "",
        now: Date = Date()
    ) async -> [MemoryEntry] {
        guard preferences.isEffectiveAutoLearningEnabled else { return [] }
        let candidates = CorrectionDetector.extractCorrections(
            from: text,
            currentAppName: currentAppName,
            currentBundleID: currentBundleID
        )
        var saved: [MemoryEntry] = []
        for candidate in candidates {
            let res = await writeGuard.write(
                scope: candidate.scope,
                appName: candidate.appName,
                bundleIdentifier: candidate.bundleIdentifier,
                kind: candidate.kind,
                text: candidate.text,
                sourceBackend: sourceBackend,
                source: .learned,
                status: .active,
                activeSecret: activeSecret,
                now: now
            )
            if case .saved(let entry) = res {
                saved.append(entry)
            }
        }
        return saved
    }

    /// Runs deterministic episode recording, skill refinement, and deterministic skill distillation synchronously (<3ms),
    /// then optionally schedules a lightweight background LLM polish when enabled.
    @discardableResult
    public func processCompletedTurn(
        _ summary: CompletedTurnSummary,
        now: Date = Date()
    ) async -> SelfLearningTurnOutcome {
        guard preferences.isEffectiveAutoLearningEnabled else {
            return SelfLearningTurnOutcome()
        }

        // 1. Learn any steering corrections given during the turn.
        var learnedCount = 0
        for note in summary.steeringNotes {
            learnedCount += await learnCorrections(
                from: note,
                sourceBackend: "fast-gui",
                activeSecret: summary.activeSecret,
                now: now
            ).count
        }

        // 2. Record Episodic Memory (FTS5).
        let episode = try? await store.recordEpisode(
            sessionID: summary.sessionID,
            prompt: summary.prompt,
            outcomeSummary: summary.finalOutcome,
            apps: summary.touchedApps,
            tools: summary.toolNames,
            stepCount: summary.stepCount,
            succeeded: summary.succeeded,
            activeSecret: summary.activeSecret,
            at: now
        )

        // 3. Refine any procedural skill that was matched/used in this turn.
        var refinedIDs: [String] = []
        for skillID in Set(summary.matchedSkillIDs) {
            let note: String?
            if summary.succeeded, let firstErr = summary.recoveryErrors.first {
                let cleanErr = String(MemoryWriteGuard.stripControlAndBidi(firstErr).prefix(110))
                note = "Recovered from: \(cleanErr)"
            } else {
                note = nil
            }
            if (try? await skillStore.recordExecutionOutcome(id: skillID, succeeded: summary.succeeded, refinementNote: note, now: now)) != nil {
                refinedIDs.append(skillID)
            }
        }

        // 4. Distill a new reusable Markdown procedural skill from successful multi-step workflows.
        var distilledID: String? = nil
        let meaningfulTools = summary.toolNames.filter {
            !["say", "note", "plan", "step_done", "done", "ask"].contains($0)
        }
        if summary.succeeded && summary.matchedSkillIDs.isEmpty && meaningfulTools.count >= 2 {
            let initialStatus: ProceduralSkillStatus = preferences.requireSkillApproval ? .pending : .active
            if let candidate = Self.distillDeterministicSkill(from: summary, status: initialStatus, now: now) {
                if let existing = await skillStore.loadSkill(id: candidate.id) {
                    if let _ = try? await skillStore.recordExecutionOutcome(
                        id: existing.id,
                        succeeded: true,
                        refinementNote: summary.recoveryErrors.first.map { "Recovered from: \($0.prefix(90))" },
                        now: now
                    ) {
                        refinedIDs.append(existing.id)
                    }
                } else if let saved = try? await skillStore.saveSkill(candidate) {
                    distilledID = saved.id
                    if enableBackgroundLLMDistillation, let provider = summary.provider, meaningfulTools.count >= 3 {
                        let localSkillStore = skillStore
                        let capturedSummary = summary
                        let capturedSkill = saved
                        Task.detached(priority: .utility) {
                            await Self.polishSkillWithLLM(
                                skill: capturedSkill,
                                summary: capturedSummary,
                                provider: provider,
                                skillStore: localSkillStore
                            )
                        }
                    }
                }
            }
        }

        return SelfLearningTurnOutcome(
            recordedEpisodeID: episode?.id,
            distilledSkillID: distilledID,
            refinedSkillIDs: refinedIDs,
            learnedCorrectionCount: learnedCount
        )
    }

    public static func distillDeterministicSkill(
        from summary: CompletedTurnSummary,
        status: ProceduralSkillStatus = .active,
        now: Date = Date()
    ) -> ProceduralSkill? {
        let cleanPrompt = MemoryWriteGuard.stripControlAndBidi(SecretRedactor.redactPatterns(summary.prompt))
        guard cleanPrompt.count >= 6 else { return nil }

        let keywords = extractKeywords(from: cleanPrompt)
        let slugBase = keywords.prefix(4).joined(separator: "-")
        let id = ProceduralSkill.slugify(slugBase.isEmpty ? cleanPrompt : slugBase)
        let name = String(cleanPrompt.prefix(56))

        let uniqueTools = orderedUnique(summary.toolNames.filter { !["say", "note", "plan", "step_done", "done", "ask"].contains($0) })
        let uniqueApps = orderedUnique(summary.touchedApps.filter {
            !SharedMemoryStore.excludedFrequentAppKeys.contains($0.lowercased())
                && !WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: nil, appName: $0)
        })

        var steps: [String] = []
        for (idx, tool) in uniqueTools.prefix(8).enumerated() {
            switch tool {
            case "open_app":
                let appDesc = uniqueApps.isEmpty ? "the required workspace app" : uniqueApps.joined(separator: ", ")
                steps.append("\(idx + 1). Open \(appDesc) (prefer Agent Desktop).")
            case "list_scoped_windows":
                steps.append("\(idx + 1). List open windows (`windows`) to collect window refs.")
            case "read_window":
                steps.append("\(idx + 1). Read target windows in background (`read_window`) without stealing focus.")
            case "web_search":
                steps.append("\(idx + 1). Run one `web_search` call to gather fresh live facts/headlines.")
            case "invoke_menu":
                steps.append("\(idx + 1). Use `invoke_menu` on the scoped window when a menu action is needed.")
            case "verify_state":
                steps.append("\(idx + 1). Verify the updated state (`verify_state`) before finishing.")
            default:
                steps.append("\(idx + 1). Execute `\(tool)` and inspect the result.")
            }
        }
        guard !steps.isEmpty else { return nil }

        let description = uniqueApps.isEmpty
            ? "Auto-learned workflow (\(uniqueTools.prefix(3).joined(separator: ", ")))"
            : "Auto-learned workflow for \(uniqueApps.prefix(3).joined(separator: ", "))"

        let triggers = Array(Set(keywords.prefix(6))).sorted()
        let skill = ProceduralSkill(
            id: id,
            name: name,
            description: description,
            triggers: triggers,
            apps: Array(uniqueApps.prefix(6)),
            stepsMarkdown: steps.joined(separator: "\n"),
            status: status,
            source: .distilled,
            useCount: 1,
            successCount: 1,
            failureCount: 0,
            version: 1,
            updatedAt: now
        )
        return try? ProceduralSkillValidator.validate(skill)
    }

    private static func polishSkillWithLLM(
        skill: ProceduralSkill,
        summary: CompletedTurnSummary,
        provider: DiscoveredAPIProvider,
        skillStore: ProceduralSkillStore
    ) async {
        let toolList = summary.toolNames.prefix(12).joined(separator: ", ")
        let appList = summary.touchedApps.prefix(6).joined(separator: ", ")
        let prompt = """
        Distill this successful macOS task into a concise JSON procedural skill (no code, no secrets, no message contents):
        Goal: \(String(summary.prompt.prefix(180)))
        Apps: \(appList)
        Tools used: \(toolList)

        Reply with JSON ONLY:
        {"name":"short title","description":"one short sentence","triggers":["kw1","kw2"],"steps":["1. ...","2. ..."]}
        """
        let req = FastGUIModelRequest(
            provider: provider,
            systemPrompt: "You extract concise, safe macOS workflow checklists in JSON only.",
            messages: [FastGUIMessage(role: "user", text: prompt)],
            maxTokens: 400,
            useFastAnthropicOptions: true,
            modelOverride: provider.fastTextModel,
            reasoningEffort: "low",
            disableThinking: true
        )
        var buffer = ""
        let collector = TextCollector()
        do {
            try await FastGUIBackend.runLiveSSE(request: req) { delta in
                await collector.append(delta)
            }
            buffer = await collector.value()
        } catch {
            return
        }
        guard let start = buffer.firstIndex(of: "{"),
              let end = buffer.lastIndex(of: "}"),
              start < end,
              let jsonData = String(buffer[start...end]).data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            return
        }
        var polished = skill
        if let n = obj["name"] as? String, !n.trimmingCharacters(in: .whitespaces).isEmpty {
            polished.name = n
        }
        if let d = obj["description"] as? String, !d.trimmingCharacters(in: .whitespaces).isEmpty {
            polished.description = d
        }
        if let tr = obj["triggers"] as? [String], !tr.isEmpty {
            polished.triggers = Array(Set(skill.triggers + tr)).sorted()
        }
        if let st = obj["steps"] as? [String], !st.isEmpty {
            polished.stepsMarkdown = st.joined(separator: "\n")
        }
        polished.updatedAt = Date()
        _ = try? await skillStore.saveSkill(polished)
    }

    private static let stopWords: Set<String> = [
        "va", "la", "cua", "cho", "toi", "minh", "giup", "duoc", "len", "sau", "do",
        "roi", "cac", "nhung", "nay", "voi", "tren", "trong", "nhu", "the", "and",
        "for", "with", "that", "this", "from", "into", "please", "help", "can", "you"
    ]

    private static func extractKeywords(from text: String) -> [String] {
        let folded = text
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .replacingOccurrences(of: "đ", with: "d")
            .replacingOccurrences(of: #"[^a-z0-9\s]+"#, with: " ", options: .regularExpression)
        var out: [String] = []
        var seen = Set<String>()
        for raw in folded.split(separator: " ") {
            let tok = String(raw)
            guard tok.count >= 3, !stopWords.contains(tok), seen.insert(tok).inserted else { continue }
            out.append(tok)
        }
        return out
    }

    private static func orderedUnique(_ items: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for item in items where seen.insert(item.lowercased()).inserted {
            out.append(item)
        }
        return out
    }
}

private actor TextCollector {
    private var text = ""
    func append(_ delta: String) { text.append(delta) }
    func value() -> String { text }
}
