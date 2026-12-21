import Foundation

public struct FloatingPillRunningStatus: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case tool
        case message
        case status
    }

    public let kind: Kind
    public let text: String

    public init(kind: Kind, text: String) {
        self.kind = kind
        self.text = text
    }
}

/// Formats live turn state into concise text/Markdown for the Figma `25:560`
/// floating pill so it never explodes into a large dialog while running.
public enum FloatingPillStatusFormatter {
    public static func runningStatus(
        transcript: [TranscriptItem],
        fallbackStatus: String,
        stoppingLabel: String,
        isStopping: Bool
    ) -> FloatingPillRunningStatus {
        if isStopping {
            return FloatingPillRunningStatus(kind: .status, text: stoppingLabel)
        }
        guard let lastUserIdx = transcript.lastIndex(where: {
            if case .user = $0.kind { return true }
            return false
        }), lastUserIdx + 1 < transcript.count else {
            return FloatingPillRunningStatus(kind: .status, text: fallbackStatus)
        }

        for item in transcript[(lastUserIdx + 1)...].reversed() {
            switch item.kind {
            case .assistant(let text, _, _, _):
                if let latestLine = latestNonEmptyMarkdownLine(in: text) {
                    return FloatingPillRunningStatus(kind: .message, text: latestLine)
                }
            case .toolCall(let call):
                let raw = call.inputSummary.isEmpty ? call.name : "\(call.name) · \(call.inputSummary)"
                let cleaned = cleanSingleLine(raw)
                if !cleaned.isEmpty {
                    return FloatingPillRunningStatus(kind: .tool, text: cleaned)
                }
            case .diagnostic(let message):
                let cleaned = cleanSingleLine(message)
                if !cleaned.isEmpty {
                    return FloatingPillRunningStatus(kind: .status, text: cleaned)
                }
            default:
                continue
            }
        }
        return FloatingPillRunningStatus(kind: .status, text: fallbackStatus)
    }

    public static func runningLine(
        transcript: [TranscriptItem],
        fallbackStatus: String,
        stoppingLabel: String,
        isStopping: Bool
    ) -> String {
        runningStatus(
            transcript: transcript,
            fallbackStatus: fallbackStatus,
            stoppingLabel: stoppingLabel,
            isStopping: isStopping
        ).text
    }

    public static func latestCompletedMarkdown(transcript: [TranscriptItem], maxLength: Int = 1200) -> String {
        guard let lastUserIdx = transcript.lastIndex(where: {
            if case .user = $0.kind { return true }
            return false
        }), lastUserIdx + 1 < transcript.count else {
            return ""
        }

        let slice = transcript[(lastUserIdx + 1)...]
        for item in slice.reversed() {
            if case .memoryConfirmation(_, let message, _, let undone) = item.kind {
                let text = undone ? "\(message) (undone)" : message
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return truncate(text, maxLength: maxLength)
                }
            }
            if case .assistant(let text, _, _, let receipt) = item.kind {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return truncate(trimmed, maxLength: maxLength)
                }
                if let receipt = receipt?.trimmingCharacters(in: .whitespacesAndNewlines), !receipt.isEmpty {
                    return truncate(receipt, maxLength: maxLength)
                }
            }
        }
        for item in slice.reversed() {
            if case .diagnostic(let message) = item.kind {
                let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return truncate(trimmed, maxLength: maxLength)
                }
            }
        }
        return ""
    }

    public static func latestCompletedSummary(transcript: [TranscriptItem], maxLength: Int = 240) -> String {
        guard let lastUserIdx = transcript.lastIndex(where: {
            if case .user = $0.kind { return true }
            return false
        }), lastUserIdx + 1 < transcript.count else {
            return ""
        }

        let slice = transcript[(lastUserIdx + 1)...]
        for item in slice.reversed() {
            if case .memoryConfirmation(_, let message, _, let undone) = item.kind {
                let cleaned = cleanSingleLine(undone ? "\(message) (undone)" : message)
                if !cleaned.isEmpty {
                    return truncate(cleaned, maxLength: maxLength)
                }
            }
            if case .assistant(let text, _, _, let receipt) = item.kind {
                let cleaned = cleanSingleLine(text)
                if !cleaned.isEmpty {
                    return truncate(cleaned, maxLength: maxLength)
                }
                if let receipt {
                    let cleanedReceipt = cleanSingleLine(receipt)
                    if !cleanedReceipt.isEmpty {
                        return truncate(cleanedReceipt, maxLength: maxLength)
                    }
                }
            }
        }
        for item in slice.reversed() {
            if case .diagnostic(let message) = item.kind {
                let cleaned = cleanSingleLine(message)
                if !cleaned.isEmpty {
                    return truncate(cleaned, maxLength: maxLength)
                }
            }
        }
        return ""
    }

    /// Extracts the last non-empty line, stripping only block-level prefixes (`#`, `>`, `- `, `* `, `• `)
    /// while preserving inline Markdown (`**bold**`, `*italic*`, `` `code` ``, `[link](url)`).
    private static func latestNonEmptyMarkdownLine(in raw: String) -> String? {
        let lines = raw.components(separatedBy: .newlines)
        for line in lines.reversed() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("```") {
                continue
            }
            var s = trimmed
            // Strip ATX heading markers (`# `, `## `, ... or lone `#`s)
            if s.hasPrefix("#") {
                let afterHashes = s.drop(while: { $0 == "#" })
                if afterHashes.isEmpty || afterHashes.first == " " || afterHashes.first == "\t" {
                    s = afterHashes.trimmingCharacters(in: .whitespaces)
                }
            }
            // Strip blockquote markers (`> `)
            while s.hasPrefix("> ") || s == ">" {
                s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            // Strip unordered bullet prefixes (or lone bullet markers) while preserving `*italic*` and `**bold**`.
            for marker in ["-", "*", "•"] {
                if s == marker {
                    s = ""
                    break
                }
                if s.hasPrefix("\(marker) ") {
                    s = String(s.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                    break
                }
            }
            let normalized = collapseWhitespace(s)
            if !normalized.isEmpty {
                return normalized
            }
        }
        return nil
    }

    private static func cleanSingleLine(_ raw: String) -> String {
        let lines = raw.components(separatedBy: .newlines).map { line -> String in
            var s = line.trimmingCharacters(in: .whitespacesAndNewlines)
            while let first = s.first, "#->*•".contains(first) {
                s.removeFirst()
                s = s.trimmingCharacters(in: .whitespaces)
            }
            return s
        }.filter { !$0.isEmpty }
        return collapseWhitespace(lines.joined(separator: " "))
    }

    private static func collapseWhitespace(_ raw: String) -> String {
        raw.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func truncate(_ text: String, maxLength: Int) -> String {
        guard maxLength > 1, text.count > maxLength else { return text }
        let prefix = text.prefix(maxLength - 1).trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(prefix)…"
    }
}
