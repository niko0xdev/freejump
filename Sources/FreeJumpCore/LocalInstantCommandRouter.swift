import AppKit
import Foundation

public struct LocalInstantAction: Equatable, Sendable {
    public let toolName: String
    public let arguments: [String: String]
    public let numericArguments: [String: Double]
    public let intArguments: [String: Int]
    public let displaySummary: String

    public init(
        toolName: String,
        arguments: [String: String] = [:],
        numericArguments: [String: Double] = [:],
        intArguments: [String: Int] = [:],
        displaySummary: String
    ) {
        self.toolName = toolName
        self.arguments = arguments
        self.numericArguments = numericArguments
        self.intArguments = intArguments
        self.displaySummary = displaySummary
    }

    public func toDictionary() -> [String: Any] {
        var dict: [String: Any] = [:]
        for (k, v) in arguments { dict[k] = v }
        for (k, v) in numericArguments { dict[k] = v }
        for (k, v) in intArguments { dict[k] = v }
        return dict
    }
}

/// Zero-latency local router for unambiguous single-step EN/VI commands.
/// Multi-step or tasky prompts (e.g. "mở chrome và check giá BTC") ALWAYS return nil
/// so the AI engine handles the complete workflow.
public enum LocalInstantCommandRouter {
    private static let taskyPatterns: [String] = [
        #"\band\b"#, #"\bthen\b"#, #"\binto\b"#, #"\bwith\b"#, #"\bfor\b"#,
        #"\bcheck\b"#, #"\bsearch\b"#, #"\bfind\b"#, #"\blook\b"#, #"\bread\b"#,
        #"\bprice\b"#, #"\babout\b"#, #"\bto\b"#, #"\bon\b"#, #"\bin\b"#,
        #"\bvà\b"#, #"\brồi\b"#, #"\bsau đó\b"#, #"\bkiểm tra\b"#, #"\bxem\b"#,
        #"\btìm\b"#, #"\bđọc\b"#, #"\bgiá\b"#, #"\bcho\b"#, #"\btrên\b"#,
        #"[,;?!]"#
    ]

    private static let knownTLDs: Set<String> = [
        "com", "org", "net", "io", "dev", "ai", "app", "co", "vn", "me", "sh", "gg", "tv", "xyz", "info", "edu", "gov"
    ]

    public static func match(
        _ rawPrompt: String,
        pointerLocation: (() -> (x: Double, y: Double))? = nil
    ) -> LocalInstantAction? {
        let trimmed = rawPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 120 else { return nil }
        let lowered = trimmed.lowercased()

        // Strip trailing period if any.
        let cleaned = lowered.hasSuffix(".") ? String(lowered.dropLast()).trimmingCharacters(in: .whitespaces) : lowered

        // Fixed single-step shortcut phrases (EN + VI).
        switch cleaned {
        case "scroll down", "cuộn xuống":
            let pt = (pointerLocation ?? currentQuartzPointer)()
            return LocalInstantAction(
                toolName: "scroll",
                numericArguments: ["x": pt.x, "y": pt.y],
                intArguments: ["dx": 0, "dy": 360],
                displaySummary: "Scrolled down"
            )
        case "scroll up", "cuộn lên":
            let pt = (pointerLocation ?? currentQuartzPointer)()
            return LocalInstantAction(
                toolName: "scroll",
                numericArguments: ["x": pt.x, "y": pt.y],
                intArguments: ["dx": 0, "dy": -360],
                displaySummary: "Scrolled up"
            )
        case "new tab", "open new tab", "tab mới", "mở tab mới":
            return LocalInstantAction(
                toolName: "press_key",
                arguments: ["combo": "cmd+t"],
                displaySummary: "Opened new tab"
            )
        case "reload", "refresh", "reload page", "tải lại", "tải lại trang":
            return LocalInstantAction(
                toolName: "press_key",
                arguments: ["combo": "cmd+r"],
                displaySummary: "Reloaded page"
            )
        case "go back", "quay lại":
            return LocalInstantAction(
                toolName: "press_key",
                arguments: ["combo": "cmd+["],
                displaySummary: "Navigated back"
            )
        case "undo", "hoàn tác":
            return LocalInstantAction(
                toolName: "press_key",
                arguments: ["combo": "cmd+z"],
                displaySummary: "Undid last action"
            )
        default:
            break
        }

        // Match: (please|hãy|giúp tôi|...) (open|launch|switch to|mở|bật|chuyển sang|chuyển qua) <target> [particles]
        // Strip trailing polite/directional particles BEFORE checking taskyPatterns so
        // "mở slack cho tôi", "mở slack lên", "open slack please" still take the 0ms path.
        let targetSource = trimmed.replacingOccurrences(of: #"\.$"#, with: "", options: .regularExpression)
        let openPattern = #"^(?:please\s+|hãy\s+|tôi\s+muốn\s+|mình\s+muốn\s+|giúp\s+tôi\s+|giúp\s+mình\s+|giùm\s+tôi\s+|giùm\s+mình\s+|cho\s+tôi\s+|can\s+you\s+|could\s+you\s+)?(?:open|launch|switch\s+to|mở|bật|vào|chuyển\s+sang|chuyển\s+qua)\s+(.+)$"#
        guard let regex = try? NSRegularExpression(pattern: openPattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: targetSource, range: NSRange(targetSource.startIndex..., in: targetSource)),
              let targetRange = Range(match.range(at: 1), in: targetSource)
        else {
            return nil
        }

        var target = String(targetSource[targetRange])
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))

        // Iteratively strip trailing Vietnamese/English polite or directional particles.
        let trailingParticles = [
            "giúp tôi", "giúp mình", "giùm tôi", "giùm mình", "cho tôi", "cho mình",
            "for me", "please", "now", "lên", "ra", "đi", "nhé", "nha", "với"
        ]
        var strippedAny = true
        while strippedAny {
            strippedAny = false
            let lowerTarget = target.lowercased()
            for particle in trailingParticles {
                if lowerTarget.hasSuffix(" " + particle) {
                    target = String(target.dropLast(particle.count + 1))
                        .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
                    strippedAny = true
                    break
                }
            }
        }

        // Now reject any remaining phrase containing multi-step connectors or task verbs.
        let targetLower = target.lowercased()
        for pattern in taskyPatterns {
            if targetLower.range(of: pattern, options: .regularExpression) != nil {
                return nil
            }
        }

        // Strip leading "app " / "ứng dụng " if present.
        for prefix in ["the app ", "app ", "ứng dụng "] {
            if target.lowercased().hasPrefix(prefix) {
                target = String(target.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                break
            }
        }
        guard !target.isEmpty, target.count <= 80 else { return nil }
        // Don't treat "open google chrome tab" or 4+ word phrases as instant app launches.
        if target.split(separator: " ").count > 3 {
            return nil
        }

        if let url = inferURL(from: target) {
            return LocalInstantAction(
                toolName: "open_url",
                arguments: ["url": url],
                displaySummary: "Opened \(url)"
            )
        }

        return LocalInstantAction(
            toolName: "open_app",
            arguments: ["app_name": target],
            displaySummary: "Opened \(target)"
        )
    }

    private static func inferURL(from target: String) -> String? {
        if target.lowercased().hasPrefix("https://") || target.lowercased().hasPrefix("http://") {
            return (try? MacToolContractValidator.validateURLString(target))
        }
        guard !target.contains(" "), target.contains(".") else { return nil }
        let lowered = target.lowercased()
        if lowered.hasSuffix(".app") || lowered.hasSuffix(".pdf") || lowered.hasSuffix(".txt") || lowered.hasSuffix(".md") {
            return nil
        }
        let hostPart = lowered.split(separator: "/", maxSplits: 1).first.map(String.init) ?? lowered
        let domain = hostPart.split(separator: ":", maxSplits: 1).first.map(String.init) ?? hostPart
        guard let tld = domain.split(separator: ".").last.map(String.init),
              knownTLDs.contains(tld),
              domain.range(of: #"^[a-z0-9-]+(?:\.[a-z0-9-]+)+$"#, options: .regularExpression) != nil else {
            return nil
        }
        let candidate = "https://\(target)"
        return (try? MacToolContractValidator.validateURLString(candidate))
    }

    private static func currentQuartzPointer() -> (x: Double, y: Double) {
        let loc = NSEvent.mouseLocation
        let screenHeight = NSScreen.screens.first?.frame.height ?? 900
        return (x: max(0, Double(loc.x)), y: max(0, Double(screenHeight - loc.y)))
    }
}
