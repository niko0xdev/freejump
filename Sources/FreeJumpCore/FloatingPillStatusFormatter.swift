import Foundation

/// Formats live turn state into concise single-line text for the Skydive-style
/// floating pill so the pill never explodes into a large dialog while running.
public enum FloatingPillStatusFormatter {
    public static func runningLine(
        transcript: [TranscriptItem],
        fallbackStatus: String,
        stoppingLabel: String,
        isStopping: Bool
    ) -> String {
        if isStopping {
            return stoppingLabel
        }
        guard let lastUserIdx = transcript.lastIndex(where: {
            if case .user = $0.kind { return true }
            return false
        }), lastUserIdx + 1 < transcript.count else {
            return fallbackStatus
        }

        for item in transcript[(lastUserIdx + 1)...].reversed() {
            switch item.kind {
            case .assistant(let text, _, _, _):
                if let latestLine = latestNonEmptyLine(in: text) {
                    return latestLine
                }
            case .toolCall(let call):
                let raw = call.inputSummary.isEmpty ? call.name : "\(call.name) · \(call.inputSummary)"
                let cleaned = cleanSingleLine(raw)
                if !cleaned.isEmpty {
                    return cleaned
                }
            case .diagnostic(let message):
                let cleaned = cleanSingleLine(message)
                if !cleaned.isEmpty {
                    return cleaned
                }
            default:
                continue
            }
        }
        return fallbackStatus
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
            if case .assistant(let text, _, _, _) = item.kind {
                let cleaned = cleanSingleLine(text)
                if !cleaned.isEmpty {
                    return truncate(cleaned, maxLength: maxLength)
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

    private static func latestNonEmptyLine(in raw: String) -> String? {
        let lines = raw.components(separatedBy: .newlines)
        for line in lines.reversed() {
            let cleaned = cleanSingleLine(line)
            if !cleaned.isEmpty {
                return cleaned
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
        let joined = lines.joined(separator: " ")
        return joined
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func truncate(_ text: String, maxLength: Int) -> String {
        guard maxLength > 1, text.count > maxLength else { return text }
        let prefix = text.prefix(maxLength - 1).trimmingCharacters(in: .whitespaces)
        return "\(prefix)…"
    }
}
