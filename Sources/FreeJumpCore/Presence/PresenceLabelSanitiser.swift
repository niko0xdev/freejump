import Foundation

/// Builds safe, short, plain-text labels for the on-screen presence overlay and VoiceOver.
/// Never accepts field values or typed text; strips control and bidirectional override
/// characters; redacts secret-shaped strings; and returns generic labels for protected apps
/// and secure text fields.
public enum PresenceLabelSanitiser {
    public static let defaultMaxLength = 32
    public static let protectedAppLabel = "Protected app"
    public static let secureFieldLabel = "Secure field"

    private static let secretPatterns: [NSRegularExpression] = {
        let patterns = [
            #"\bsk[-_][A-Za-z0-9_-]{8,}"#,
            #"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{12,}"#,
            #"\bAIza[0-9A-Za-z_-]{16,}"#,
            #"\bAKIA[0-9A-Z]{16}\b"#,
            #"\beyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)?"#,
            #"(?i)\bBearer\s+[A-Za-z0-9._~+/=-]{8,}"#,
            #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#,
            #"\b[A-Za-z0-9+/=_-]{28,}\b"#
        ]
        return patterns.compactMap { try? NSRegularExpression(pattern: $0) }
    }()

    public static func shouldSuppressTargetRect(
        bundleIdentifier: String?,
        appName: String?,
        isSecureField: Bool
    ) -> Bool {
        if isSecureField { return true }
        return WindowScopeManager.isBlockedApp(bundleIdentifier: bundleIdentifier, appName: appName ?? "")
    }

    public static func sanitizeRaw(
        _ raw: String?,
        maxLength: Int = defaultMaxLength,
        activeSecret: String = ""
    ) -> String {
        guard let raw, !raw.isEmpty else { return "" }
        let limit = max(1, maxLength)

        var cleaned = String()
        cleaned.reserveCapacity(raw.count)
        for scalar in raw.unicodeScalars {
            // Strip Unicode bidirectional overrides, isolates, marks, and all format chars (Cf).
            if (0x202A...0x202E).contains(scalar.value)
                || (0x2066...0x2069).contains(scalar.value)
                || scalar.value == 0x200E
                || scalar.value == 0x200F
                || scalar.value == 0x061C
                || scalar.properties.generalCategory == .format {
                continue
            }
            if scalar.properties.isWhitespace || CharacterSet.controlCharacters.contains(scalar) {
                cleaned.append(" ")
            } else {
                cleaned.unicodeScalars.append(scalar)
            }
        }

        let collapsed = cleaned
            .split(whereSeparator: { $0 == " " })
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return "" }

        var redacted = SecretRedactor.redact(collapsed, secret: activeSecret)
        for regex in secretPatterns {
            let range = NSRange(redacted.startIndex..<redacted.endIndex, in: redacted)
            redacted = regex.stringByReplacingMatches(in: redacted, range: range, withTemplate: "[redacted]")
        }

        // Guard against active secret case where redaction introduced extra length before truncation.
        if redacted.count <= limit {
            return redacted
        }
        if limit == 1 {
            return "…"
        }
        return String(redacted.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    public static func humanisedRole(_ role: String?) -> String {
        guard let role, !role.isEmpty else { return "" }
        switch role {
        case "AXButton": return "button"
        case "AXTextField": return "field"
        case "AXSearchField": return "search"
        case "AXTextArea": return "text area"
        case "AXComboBox": return "combo box"
        case "AXLink": return "link"
        case "AXMenuItem": return "menu item"
        case "AXMenuButton": return "menu button"
        case "AXCheckBox": return "checkbox"
        case "AXRadioButton": return "radio"
        case "AXPopUpButton": return "pop-up"
        case "AXTab": return "tab"
        case "AXCell": return "cell"
        case "AXRow": return "row"
        case "AXWindow": return "window"
        case "AXSecureTextField": return "secure field"
        default:
            return role.replacingOccurrences(of: "AX", with: "").lowercased()
        }
    }

    /// Constructs a safe overlay label from action verb, role, and short title only.
    /// Field values and typed text are intentionally omitted from the signature.
    public static func label(
        actionVerb: String?,
        role: String? = nil,
        title: String? = nil,
        appName: String? = nil,
        bundleIdentifier: String? = nil,
        isSecureField: Bool = false,
        maxLength: Int = defaultMaxLength,
        activeSecret: String = ""
    ) -> String {
        if WindowScopeManager.isBlockedApp(bundleIdentifier: bundleIdentifier, appName: appName ?? "") {
            return protectedAppLabel
        }
        if isSecureField || role == "AXSecureTextField" {
            return secureFieldLabel
        }

        let verb = sanitizeRaw(actionVerb, maxLength: maxLength, activeSecret: activeSecret)
        let safeTitle = sanitizeRaw(title, maxLength: maxLength, activeSecret: activeSecret)
        let safeRole = humanisedRole(role)
        let safeApp = sanitizeRaw(appName, maxLength: maxLength, activeSecret: activeSecret)

        let target: String
        if !safeTitle.isEmpty {
            target = safeTitle
        } else if !safeRole.isEmpty {
            target = safeRole
        } else if !safeApp.isEmpty {
            target = safeApp
        } else {
            target = ""
        }

        let combined: String
        if !verb.isEmpty && !target.isEmpty {
            combined = "\(verb) \(target)"
        } else if !verb.isEmpty {
            combined = verb
        } else {
            combined = target
        }

        return sanitizeRaw(combined, maxLength: maxLength, activeSecret: activeSecret)
    }
}
