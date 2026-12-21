import Foundation

public enum URLSchemeAction: Equatable, Sendable {
    case open
    case prefillAsk(prompt: String)
    case prefillGuide(prompt: String)
    case doctor
}

/// Safely parses `freejump://` URLs.
///
/// Security invariant: external URLs NEVER auto-execute mutating actions.
/// `freejump://ask` and `freejump://guide` strictly prefill the floating pill after
/// stripping control/bidi characters and capping length at 2,000 characters.
public enum URLSchemeRouter {
    public static let scheme = "freejump"
    public static let maxPromptLength = 2000

    public static func parse(_ url: URL) -> URLSchemeAction? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        let host = (url.host ?? "").lowercased()
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let rawPrompt = comps?.queryItems?.first(where: { $0.name == "prompt" })?.value ?? ""
        let safePrompt = sanitisePrompt(rawPrompt)

        switch host {
        case "", "open":
            return .open
        case "doctor":
            return .doctor
        case "ask":
            return .prefillAsk(prompt: safePrompt)
        case "guide":
            return .prefillGuide(prompt: safePrompt)
        default:
            return nil
        }
    }

    public static func sanitisePrompt(_ raw: String) -> String {
        let strippedBidi = raw
            .replacingOccurrences(of: "\u{202A}", with: "")
            .replacingOccurrences(of: "\u{202B}", with: "")
            .replacingOccurrences(of: "\u{202C}", with: "")
            .replacingOccurrences(of: "\u{202D}", with: "")
            .replacingOccurrences(of: "\u{202E}", with: "")
            .replacingOccurrences(of: "\u{2066}", with: "")
            .replacingOccurrences(of: "\u{2067}", with: "")
            .replacingOccurrences(of: "\u{2068}", with: "")
            .replacingOccurrences(of: "\u{2069}", with: "")
        let filteredScalars = strippedBidi.unicodeScalars.filter { scalar in
            if scalar.value == 0x09 || scalar.value == 0x0A || scalar.value == 0x0D { return true }
            if scalar.value < 0x20 || scalar.value == 0x7F { return false }
            if scalar.properties.generalCategory == .format { return false }
            return true
        }
        return String(String(String.UnicodeScalarView(filteredScalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(maxPromptLength))
    }
}
