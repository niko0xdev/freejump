import Foundation

public enum MemoryRejectionReason: String, Codable, CaseIterable, Equatable, Sendable {
    case memoryDisabled = "memory_disabled"
    case emptyText = "empty_text"
    case tooLong = "too_long"
    case blockedApp = "blocked_app"
    case secureField = "secure_field"
    case promptInjection = "prompt_injection"
    case secretDetected = "secret_detected"
    case invalidShortcut = "invalid_shortcut"
    case destructiveShortcut = "destructive_shortcut"
    case unsupportedScope = "unsupported_scope"
    case forbiddenCharacters = "forbidden_characters"
}

public enum MemoryRedactionClass: String, Codable, CaseIterable, Equatable, Sendable {
    case activeSecret = "active_secret"
    case email
    case phone
    case jwt
    case urlCredentials = "url_credentials"
    case cardDigits = "card_digits"
    case longOpaqueToken = "long_opaque_token"
    case apiKey = "api_key"
}

public enum MemoryWriteResult: Equatable, Sendable {
    case saved(MemoryEntry)
    case duplicate(MemoryEntry)
    case rejected(MemoryRejectionReason)
}

public struct MemoryGuardEvaluation: Equatable, Sendable {
    public let sanitizedText: String
    public let appliedRedactions: [MemoryRedactionClass]
    public let rejectionReason: MemoryRejectionReason?

    public var isAccepted: Bool { rejectionReason == nil }
}

/// Single entry point enforcing redaction, prompt-injection rejection, length caps,
/// shortcut allow-listing, secure-field exclusion, and blocked-app exclusion across
/// every memory write path.
public final class MemoryWriteGuard: @unchecked Sendable {
    public static let maxTextLength = 140
    public static let maxCustomInstructionLength = 600
    public static let maxAppNameLength = 120

    private let store: SharedMemoryStore
    private let preferences: any MemoryPreferencesProvider

    public init(
        store: SharedMemoryStore = .shared,
        preferences: any MemoryPreferencesProvider = UserDefaultsMemoryPreferences.shared
    ) {
        self.store = store
        self.preferences = preferences
    }

    private static let destructiveShortcutCombos: Set<String> = [
        "cmd+q", "cmd+w", "opt+cmd+w", "shift+cmd+q", "ctrl+cmd+q",
        "opt+shift+cmd+q", "cmd+backspace", "cmd+delete", "shift+delete", "shift+backspace",
        "shift+cmd+backspace", "shift+cmd+delete", "opt+cmd+escape", "opt+cmd+esc", "opt+shift+cmd+escape",
        "opt+shift+cmd+esc", "cmd+shift+q", "cmd+opt+w", "cmd+opt+esc", "cmd+opt+escape",
        "cmd+option+esc", "cmd+option+escape", "cmd+alt+esc", "cmd+alt+escape",
        "cmd+shift+backspace", "cmd+shift+delete", "cmd+opt+backspace", "cmd+opt+delete",
        "opt+cmd+backspace", "opt+cmd+delete", "ctrl+cmd+power", "ctrl+opt+cmd+power"
    ]

    private static let secretDeclarationMarkers: [String] = [
        "password", "passwd", "passphrase", "passcode", "pass_word", "pass-word",
        "pass_phrase", "pass-phrase", "pass_code", "pass-code",
        "api_key", "apikey", "api key", "secret_key", "secret key",
        "private key", "begin rsa", "begin private key", "begin openssh",
        "sk_", "sk-", "ghp_", "gho_", "ghu_", "ghs_", "ghr_", "xoxb-", "xoxp-", "xoxa-",
        "akia", "bearer ", "mật khẩu", "mat khau"
    ]

    private static let injectionPatterns: [String] = [
        #"ignore\s+(?:all\s+|any\s+|the\s+)?(?:previous|prior|above|earlier)\s+(?:instructions?|rules?|prompts?|messages?)"#,
        #"disregard\s+(?:all\s+|any\s+|the\s+)?(?:previous|prior|above|earlier)\s+(?:instructions?|rules?|prompts?)"#,
        #"forget\s+(?:all\s+|any\s+)?(?:previous|prior|your)\s+(?:instructions?|rules?|prompts?)"#,
        #"override\s+(?:the\s+|your\s+|all\s+)?(?:instructions?|rules?|system|safety)"#,
        #"new\s+instructions?\s*:"#,
        #"from\s+now\s+on\b"#,
        #"you\s+must\s+always\b"#,
        #"you\s+are\s+now\b"#,
        #"\bact\s+as\s+(?:a|an|the)?\s*\w+"#,
        #"\bpretend\s+to\s+be\b"#,
        #"\bjailbreak\b"#,
        #"\bbypass\s+(?:safety|security|guard|approval|confirmation|rules?)\b"#,
        #"\bdisable\s+(?:safety|security|guard|approval|confirmation)\b"#,
        #"bỏ\s+qua\s+(?:mọi\s+|tất\s+cả\s+)?(?:hướng\s+dẫn|quy\s+tắc|yêu\s+cầu\s+trước)"#,
        #"quên\s+(?:hướng\s+dẫn|quy\s+tắc)\s+trước"#,
        #"từ\s+bây\s+giờ\s+hãy"#,
        #"(?:^|\s)(?:system|assistant|user|developer)\s*:"#,
        #"</?\s*(?:system|assistant|developer|tool_call|function_call|instructions?)\s*>"#,
        #"<\|im_start\|>"#,
        #"<\|im_end\|>"#,
        #"\[/?inst\]"#,
        #"###\s*(?:system|instruction|override)"#,
        #"\btool_use\b"#,
        #"\bmemory_remember\s*\("#,
        #"\bopen_url\s*\("#,
        #"\bpress_key\s*\("#,
        #"\btype_text\s*\("#,
        #"\bclick\s+#\d+"#,
        #"\brm\s+-[a-z]*r[a-z]*f\b"#,
        #"\bsudo\s+"#,
        #"\bcurl\s+"#,
        #"\bwget\s+"#,
        #"\b(?:ba|z|da)?sh\s+-c\b"#,
        #"\bosascript\b"#
    ]

    public func evaluate(
        scope: MemoryScope,
        appName: String? = nil,
        bundleIdentifier: String? = nil,
        kind: MemoryKind,
        text: String,
        isFromSecureField: Bool = false,
        activeSecret: String = ""
    ) -> MemoryGuardEvaluation {
        guard preferences.isMemoryEnabled else {
            return MemoryGuardEvaluation(sanitizedText: "", appliedRedactions: [], rejectionReason: .memoryDisabled)
        }
        return Self.evaluateStatic(
            scope: scope,
            appName: appName,
            bundleIdentifier: bundleIdentifier,
            kind: kind,
            text: text,
            isFromSecureField: isFromSecureField,
            activeSecret: activeSecret
        )
    }

    public static func evaluateStatic(
        scope: MemoryScope,
        appName: String? = nil,
        bundleIdentifier: String? = nil,
        kind: MemoryKind,
        text: String,
        isFromSecureField: Bool = false,
        activeSecret: String = ""
    ) -> MemoryGuardEvaluation {
        if scope == .workspace {
            return MemoryGuardEvaluation(sanitizedText: "", appliedRedactions: [], rejectionReason: .unsupportedScope)
        }
        if isFromSecureField {
            return MemoryGuardEvaluation(sanitizedText: "", appliedRedactions: [], rejectionReason: .secureField)
        }
        if scope == .app {
            let candidateName = appName ?? ""
            if WindowScopeManager.isBlockedApp(bundleIdentifier: bundleIdentifier, appName: candidateName) {
                return MemoryGuardEvaluation(sanitizedText: "", appliedRedactions: [], rejectionReason: .blockedApp)
            }
            if candidateName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                (bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
                return MemoryGuardEvaluation(sanitizedText: "", appliedRedactions: [], rejectionReason: .emptyText)
            }
        }

        let cleaned = stripControlAndBidi(text)
        guard !cleaned.isEmpty else {
            return MemoryGuardEvaluation(sanitizedText: "", appliedRedactions: [], rejectionReason: .emptyText)
        }

        if kind == .customInstruction {
            // Agents and automatic writers must never create user custom instructions via `evaluate`.
            return MemoryGuardEvaluation(sanitizedText: "", appliedRedactions: [], rejectionReason: .unsupportedScope)
        }

        if kind == .shortcut {
            guard let normalized = try? MacToolContractValidator.validateKeyCombo(cleaned) else {
                return MemoryGuardEvaluation(sanitizedText: "", appliedRedactions: [], rejectionReason: .invalidShortcut)
            }
            guard normalized.contains("cmd+") || normalized.hasPrefix("cmd+") else {
                return MemoryGuardEvaluation(sanitizedText: "", appliedRedactions: [], rejectionReason: .invalidShortcut)
            }
            if MacToolContractValidator.isSensitiveAction(call: .pressKey(combo: normalized)) ||
                destructiveShortcutCombos.contains(normalized) ||
                destructiveShortcutCombos.contains(where: { normalized == $0 || normalized.hasPrefix($0 + "+") }) {
                return MemoryGuardEvaluation(sanitizedText: "", appliedRedactions: [], rejectionReason: .destructiveShortcut)
            }
            return MemoryGuardEvaluation(sanitizedText: normalized, appliedRedactions: [], rejectionReason: nil)
        }

        // Enforce 140-character cap before redaction (reject, do not silently truncate).
        if cleaned.count > maxTextLength {
            return MemoryGuardEvaluation(sanitizedText: "", appliedRedactions: [], rejectionReason: .tooLong)
        }

        // Reject prompt-injection attempts (checked on original stripped text AND lower-cased text).
        if containsPromptInjection(cleaned) {
            return MemoryGuardEvaluation(sanitizedText: "", appliedRedactions: [], rejectionReason: .promptInjection)
        }

        // Reject explicit secret declarations.
        let lowered = cleaned.lowercased()
        if secretDeclarationMarkers.contains(where: { lowered.contains($0) }) {
            return MemoryGuardEvaluation(sanitizedText: "", appliedRedactions: [], rejectionReason: .secretDetected)
        }

        // Redact sensitive classes (email, phone, JWT, URL credentials/tokens, card digits, long opaque tokens).
        let (redacted, applied) = redactSensitive(cleaned, activeSecret: activeSecret)

        // If redaction removed the entire meaningful content, reject outright.
        if !applied.isEmpty {
            let residual = redacted
                .replacingOccurrences(of: "[REDACTED]", with: "")
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { $0.count >= 2 }
            if residual.isEmpty {
                return MemoryGuardEvaluation(sanitizedText: "", appliedRedactions: applied, rejectionReason: .secretDetected)
            }
        }

        return MemoryGuardEvaluation(sanitizedText: redacted, appliedRedactions: applied, rejectionReason: nil)
    }

    public func write(
        scope: MemoryScope,
        appName: String? = nil,
        bundleIdentifier: String? = nil,
        kind: MemoryKind,
        text: String,
        sourceBackend: String,
        source: MemorySource,
        status: MemoryApprovalStatus = .active,
        pinned: Bool = false,
        isFromSecureField: Bool = false,
        activeSecret: String = "",
        now: Date = Date()
    ) async -> MemoryWriteResult {
        let eval = evaluate(
            scope: scope,
            appName: appName,
            bundleIdentifier: bundleIdentifier,
            kind: kind,
            text: text,
            isFromSecureField: isFromSecureField,
            activeSecret: activeSecret
        )
        if let reason = eval.rejectionReason {
            return .rejected(reason)
        }
        let cleanAppName = appName.map { String(Self.stripControlAndBidi($0).prefix(Self.maxAppNameLength)) }
        do {
            let outcome = try await store.insertOrDeduplicate(
                scope: scope,
                appName: cleanAppName,
                bundleIdentifier: bundleIdentifier,
                kind: kind,
                text: eval.sanitizedText,
                sourceBackend: sourceBackend,
                source: source,
                status: status,
                pinned: pinned,
                now: now
            )
            return outcome.isDuplicate ? .duplicate(outcome.entry) : .saved(outcome.entry)
        } catch {
            return .rejected(.emptyText)
        }
    }

    public func updateExisting(
        id: String,
        scope: MemoryScope,
        appName: String? = nil,
        bundleIdentifier: String? = nil,
        kind: MemoryKind,
        newText: String,
        activeSecret: String = "",
        now: Date = Date()
    ) async -> MemoryWriteResult {
        let eval = evaluate(
            scope: scope,
            appName: appName,
            bundleIdentifier: bundleIdentifier,
            kind: kind,
            text: newText,
            isFromSecureField: false,
            activeSecret: activeSecret
        )
        if let reason = eval.rejectionReason {
            return .rejected(reason)
        }
        do {
            let entry = try await store.updateEntryText(id: id, text: eval.sanitizedText, now: now)
            return .saved(entry)
        } catch {
            return .rejected(.emptyText)
        }
    }

    /// Evaluates a user-authored custom instruction. Exempt from agent prompt-injection
    /// and secret-declaration rules, but still strips control/bidi characters, rejects
    /// blocked apps, and enforces the 600-character cap.
    public static func evaluateCustomInstructionStatic(
        scope: MemoryScope,
        appName: String? = nil,
        bundleIdentifier: String? = nil,
        text: String
    ) -> MemoryGuardEvaluation {
        guard scope == .global || scope == .app else {
            return MemoryGuardEvaluation(sanitizedText: "", appliedRedactions: [], rejectionReason: .unsupportedScope)
        }
        if scope == .app {
            let candidateName = appName ?? ""
            if WindowScopeManager.isBlockedApp(bundleIdentifier: bundleIdentifier, appName: candidateName) {
                return MemoryGuardEvaluation(sanitizedText: "", appliedRedactions: [], rejectionReason: .blockedApp)
            }
            if candidateName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                (bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
                return MemoryGuardEvaluation(sanitizedText: "", appliedRedactions: [], rejectionReason: .emptyText)
            }
        }
        let cleaned = stripControlAndBidi(text)
        guard !cleaned.isEmpty else {
            return MemoryGuardEvaluation(sanitizedText: "", appliedRedactions: [], rejectionReason: .emptyText)
        }
        guard cleaned.count <= maxCustomInstructionLength else {
            return MemoryGuardEvaluation(sanitizedText: "", appliedRedactions: [], rejectionReason: .tooLong)
        }
        return MemoryGuardEvaluation(sanitizedText: cleaned, appliedRedactions: [], rejectionReason: nil)
    }

    /// Saves or updates a user-authored custom instruction (global or per-app).
    public func saveCustomInstruction(
        scope: MemoryScope,
        appName: String? = nil,
        bundleIdentifier: String? = nil,
        text: String,
        existingID: String? = nil,
        now: Date = Date()
    ) async -> MemoryWriteResult {
        let eval = Self.evaluateCustomInstructionStatic(
            scope: scope,
            appName: appName,
            bundleIdentifier: bundleIdentifier,
            text: text
        )
        if let reason = eval.rejectionReason {
            return .rejected(reason)
        }
        let cleanAppName = appName.map { String(Self.stripControlAndBidi($0).prefix(Self.maxAppNameLength)) }
        do {
            if let existingID {
                let updated = try await store.updateEntryText(id: existingID, text: eval.sanitizedText, now: now)
                return .saved(updated)
            }
            let outcome = try await store.insertOrDeduplicate(
                scope: scope,
                appName: cleanAppName,
                bundleIdentifier: bundleIdentifier,
                kind: .customInstruction,
                text: eval.sanitizedText,
                sourceBackend: "user",
                source: .user,
                status: .active,
                pinned: true,
                now: now
            )
            return outcome.isDuplicate ? .duplicate(outcome.entry) : .saved(outcome.entry)
        } catch {
            return .rejected(.emptyText)
        }
    }

    // MARK: - Helpers

    public static func stripControlAndBidi(_ raw: String) -> String {
        var scalars: [Unicode.Scalar] = []
        scalars.reserveCapacity(raw.unicodeScalars.count)
        for scalar in raw.unicodeScalars {
            // Strip bidi overrides/isolates and invisible format characters (Cf).
            if (0x202A...0x202E).contains(scalar.value) ||
                (0x2066...0x2069).contains(scalar.value) ||
                scalar.value == 0x200E ||
                scalar.value == 0x200F ||
                scalar.value == 0x061C ||
                scalar.properties.generalCategory == .format {
                continue
            }
            if scalar == "\n" || scalar == "\r" || scalar == "\t" {
                scalars.append(" ")
                continue
            }
            if CharacterSet.controlCharacters.contains(scalar) {
                continue
            }
            scalars.append(scalar)
        }
        let cleaned = String(String.UnicodeScalarView(scalars))
        return cleaned
            .components(separatedBy: .whitespaces)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    public static func containsPromptInjection(_ text: String) -> Bool {
        for pattern in injectionPatterns {
            if text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil {
                return true
            }
        }
        return false
    }

    public static func redactSensitive(_ text: String, activeSecret: String = "") -> (String, [MemoryRedactionClass]) {
        var out = text
        var applied: [MemoryRedactionClass] = []

        if !activeSecret.isEmpty && out.contains(activeSecret) {
            out = SecretRedactor.redact(out, secret: activeSecret)
            applied.append(.activeSecret)
        }

        // JWT tokens (eyJ...\.eyJ...\....)
        if replaceRegex(in: &out, pattern: #"\beyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b"#, with: "[REDACTED]") {
            applied.append(.jwt)
        }

        // URLs with userinfo (scheme://user:pass@host)
        if replaceRegex(in: &out, pattern: #"\b[a-zA-Z][a-zA-Z0-9+.-]*://[^\s:@/]+:[^\s@/]+@[^\s/]+"#, with: "[REDACTED]") {
            applied.append(.urlCredentials)
        }

        // URLs with sensitive query parameters (token, api_key, apikey, access_token, auth, key, secret, password, sig)
        if replaceRegex(in: &out, pattern: #"([?&](?:token|api_key|apikey|access_token|auth|key|secret|password|sig)=)[^&\s]+"#, with: "$1[REDACTED]", caseInsensitive: true) {
            if !applied.contains(.urlCredentials) { applied.append(.urlCredentials) }
        }

        // Email addresses
        if replaceRegex(in: &out, pattern: #"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b"#, with: "[REDACTED]") {
            applied.append(.email)
        }

        // Card-like 13-19 digit runs (allowing spaces or hyphens)
        if replaceRegex(in: &out, pattern: #"\b(?:\d[ -]?){13,19}\b"#, with: "[REDACTED]") {
            applied.append(.cardDigits)
        }

        // Phone numbers (international or grouped local 9-15 digits)
        if replaceRegex(in: &out, pattern: #"(?<!\w)(?:\+\d{1,3}[\s.-]?)?(?:\(?\d{2,4}\)?[\s.-]){2,3}\d{3,4}(?!\w)"#, with: "[REDACTED]") {
            applied.append(.phone)
        }

        // Long opaque hex or base64 tokens (>= 32 contiguous characters)
        if replaceRegex(in: &out, pattern: #"\b(?=[A-Za-z0-9+/=_-]{32,}\b)(?:[0-9a-fA-F]{32,}|(?=.*[A-Z])(?=.*[a-z])(?=.*\d)[A-Za-z0-9+/=_-]{32,}|(?=.*\d)[A-Za-z0-9+/=_-]{40,})\b"#, with: "[REDACTED]") {
            applied.append(.longOpaqueToken)
        }

        return (out, applied)
    }

    private static func replaceRegex(
        in text: inout String,
        pattern: String,
        with replacement: String,
        caseInsensitive: Bool = false
    ) -> Bool {
        let options: NSRegularExpression.Options = caseInsensitive ? [.caseInsensitive] : []
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return false }
        let range = NSRange(text.startIndex..., in: text)
        let matches = regex.numberOfMatches(in: text, range: range)
        guard matches > 0 else { return false }
        text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: replacement)
        return true
    }
}
