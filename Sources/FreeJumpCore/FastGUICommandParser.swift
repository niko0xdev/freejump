import Foundation

public enum FastGUICommand: Equatable, Sendable {
    case openApp(String)
    case openURL(url: String, appName: String?)
    case move(x: Double, y: Double)
    case click(x: Double, y: Double, button: String, clicks: Int)
    case drag(x1: Double, y1: Double, x2: Double, y2: Double)
    case typeText(text: String, submit: Bool)
    case paste(text: String, submit: Bool)
    case pressKey(String)
    case holdKey(String)
    case releaseKey(String)
    case scroll(x: Double, y: Double, dx: Int, dy: Int)
    case scrollWindow(dx: Int, dy: Int)
    case inspect(x: Int, y: Int, w: Int, h: Int)
    case look
    case elementPress(id: Int)
    case elementFocus(id: Int)
    case elementType(id: Int, text: String, submit: Bool)
    case elementPaste(id: Int, text: String, submit: Bool)
    case elementScroll(id: Int, dx: Int, dy: Int)
    case elementAction(id: Int, actionName: String)
    case note(String)
    case remember(String)
    case drawBox(x: Double, y: Double, w: Double, h: Double, label: String?)
    case drawElementBox(id: Int, label: String?)
    case drawArrow(x1: Double, y1: Double, x2: Double, y2: Double, label: String?)
    case drawStep(number: Int, x: Double, y: Double, label: String?)
    case drawElementStep(number: Int, id: Int, label: String?)
    case drawLabel(x: Double, y: Double, text: String)
    case clearDrawings
    case delegate(planJSON: String)
    case wait(milliseconds: Int)
    case say(String)
    case done(String)

    /// True for commands that mutate live OS input/window state.
    public var isMutating: Bool {
        switch self {
        case .openApp, .openURL, .move, .click, .drag, .typeText, .paste,
             .pressKey, .holdKey, .releaseKey, .scroll, .scrollWindow,
             .elementPress, .elementFocus, .elementType, .elementPaste, .elementScroll, .elementAction:
            return true
        case .inspect, .look, .note, .remember, .delegate, .drawBox, .drawElementBox, .drawArrow, .drawStep, .drawElementStep, .drawLabel, .clearDrawings,
             .wait, .say, .done:
            return false
        }
    }

    public var isRelease: Bool {
        if case .releaseKey = self { return true }
        return false
    }

    public var isOverlayAnnotation: Bool {
        switch self {
        case .drawBox, .drawElementBox, .drawArrow, .drawStep, .drawElementStep, .drawLabel, .clearDrawings:
            return true
        default:
            return false
        }
    }
}

/// FreeFall-style incremental line-command parser.
/// Emits each command as soon as its newline arrives so GUI actions run while the model streams.
public struct FastGUICommandParser: Sendable {
    private var buffer = ""
    private var proseLines: [String] = []
    private var inCodeFence = false

    public init() {}

    public mutating func consume(_ chunk: String) -> [FastGUICommand] {
        buffer.append(chunk)
        var emitted: [FastGUICommand] = []
        while let nl = findCompleteLineEnd(in: buffer) {
            let line = String(buffer[..<nl]).replacingOccurrences(of: "\r", with: "")
            buffer.removeSubrange(...nl)
            if let cmd = parseLine(line) {
                emitted.append(cmd)
            }
        }
        return emitted
    }

    /// Finds the next newline that is NOT inside an unclosed quoted string of a `done`/`say`/`answer`/`paste` line,
    /// so multiline Markdown answers and pasted text stay intact instead of truncating at line 1.
    private func findCompleteLineEnd(in text: String) -> String.Index? {
        var openQuote: Character? = nil
        var escaped = false
        let trimmedStart = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let allowMultiline = trimmedStart.hasPrefix("done ") || trimmedStart.hasPrefix("done\"")
            || trimmedStart.hasPrefix("say ") || trimmedStart.hasPrefix("say\"")
            || trimmedStart.hasPrefix("finish ") || trimmedStart.hasPrefix("finish\"")
            || trimmedStart.hasPrefix("answer ") || trimmedStart.hasPrefix("answer\"")
            || trimmedStart.hasPrefix("paste ") || trimmedStart.hasPrefix("paste\"")

        var i = text.startIndex
        while i < text.endIndex {
            let ch = text[i]
            if allowMultiline {
                if escaped {
                    escaped = false
                } else if ch == "\\" && openQuote != nil {
                    escaped = true
                } else if let opener = openQuote {
                    if (opener == "\"" && ch == "\"") || (opener == "\u{201C}" && ch == "\u{201D}") {
                        openQuote = nil
                    }
                } else if ch == "\"" || ch == "\u{201C}" {
                    openQuote = ch
                } else if ch == "\n" {
                    return i
                }
            } else if ch == "\n" {
                return i
            }
            i = text.index(after: i)
        }
        return nil
    }

    public mutating func flush() -> (commands: [FastGUICommand], prose: String) {
        var emitted: [FastGUICommand] = []
        if !buffer.isEmpty {
            let tail = buffer.replacingOccurrences(of: "\r", with: "")
            buffer = ""
            if let cmd = parseLine(tail) {
                emitted.append(cmd)
            }
        }
        let prose = proseLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (emitted, prose)
    }

    public mutating func parseLine(_ rawLine: String) -> FastGUICommand? {
        var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return nil }
        if line.hasPrefix("```") {
            inCodeFence.toggle()
            return nil
        }

        // Strip common list bullets, numbering, and wrapping inline backticks.
        if let range = line.range(of: #"^(?:[-*•]\s+|\d+[.)]\s+)"#, options: .regularExpression) {
            line = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        }
        if line.hasPrefix("`") && line.hasSuffix("`") && line.count >= 2 {
            line = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        guard !line.isEmpty else { return nil }

        // Split verb from remainder.
        let verbRange = line.range(of: #"^[a-zA-Z_]+"#, options: .regularExpression)
        guard let verbRange else {
            proseLines.append(rawLine)
            return nil
        }
        let verb = String(line[verbRange]).lowercased()
        let rest = String(line[verbRange.upperBound...]).trimmingCharacters(in: .whitespaces)

        switch verb {
        case "open":
            let strings = parseQuotedStrings(rest)
            if strings.count >= 2 {
                let first = strings[0]
                let second = strings[1]
                if looksLikeURL(first) {
                    return .openURL(url: first, appName: second)
                }
            }
            if let first = strings.first {
                if looksLikeURL(first) {
                    return .openURL(url: first, appName: nil)
                }
                return .openApp(first)
            }
            if !rest.isEmpty {
                if looksLikeURL(rest) { return .openURL(url: rest, appName: nil) }
                return .openApp(rest)
            }
            return nil

        case "open_url", "openurl":
            let strings = parseQuotedStrings(rest)
            guard let url = strings.first ?? (rest.isEmpty ? nil : rest.split(separator: " ").first.map(String.init)) else {
                return nil
            }
            let appName = strings.count >= 2 ? strings[1] : nil
            return .openURL(url: url, appName: appName)

        case "move", "hover", "mouse_move":
            let nums = parseNumbers(rest)
            guard nums.count >= 2 else {
                proseLines.append(rawLine)
                return nil
            }
            return .move(x: nums[0], y: nums[1])

        case "click", "rightclick", "right_click":
            if let elID = parseElementID(rest) {
                return .elementPress(id: elID)
            }
            let nums = parseNumbers(rest)
            guard nums.count >= 2 else {
                proseLines.append(rawLine)
                return nil
            }
            let lowered = rest.lowercased()
            let button = (verb != "click" || lowered.contains("right")) ? "right" : "left"
            let clicks = (lowered.contains("x2") || lowered.contains("double")) ? 2 : 1
            return .click(x: nums[0], y: nums[1], button: button, clicks: clicks)

        case "double", "doubleclick", "double_click":
            let nums = parseNumbers(rest)
            guard nums.count >= 2 else {
                proseLines.append(rawLine)
                return nil
            }
            return .click(x: nums[0], y: nums[1], button: "left", clicks: 2)

        case "drag":
            let nums = parseNumbers(rest)
            guard nums.count >= 4 else {
                proseLines.append(rawLine)
                return nil
            }
            return .drag(x1: nums[0], y1: nums[1], x2: nums[2], y2: nums[3])

        case "focus":
            if let elID = parseElementID(rest) {
                return .elementFocus(id: elID)
            }
            proseLines.append(rawLine)
            return nil

        case "action":
            guard let elID = parseLeadingElementID(rest),
                  let actionName = parseQuotedStrings(rest).first,
                  !actionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                proseLines.append(rawLine)
                return nil
            }
            return .elementAction(id: elID, actionName: actionName.trimmingCharacters(in: .whitespacesAndNewlines))

        case "delegate":
            let json = rest.trimmingCharacters(in: .whitespacesAndNewlines)
            guard json.hasPrefix("{") && json.hasSuffix("}") else {
                proseLines.append(rawLine)
                return nil
            }
            return .delegate(planJSON: json)

        case "inspect":
            let nums = parseNumbers(rest)
            guard nums.count >= 4 else {
                proseLines.append(rawLine)
                return nil
            }
            return .inspect(
                x: max(0, Int(nums[0].rounded())),
                y: max(0, Int(nums[1].rounded())),
                w: max(16, Int(nums[2].rounded())),
                h: max(16, Int(nums[3].rounded()))
            )

        case "type", "write":
            let elID = parseLeadingElementID(rest)
            let strings = parseQuotedStrings(rest)
            guard var text = strings.first else {
                proseLines.append(rawLine)
                return nil
            }
            var submit = false
            if text.hasSuffix("\n") {
                submit = true
                text.removeLast()
            }
            if let elID {
                return .elementType(id: elID, text: text, submit: submit)
            }
            guard !text.isEmpty else { return submit ? .pressKey("return") : nil }
            return .typeText(text: text, submit: submit)

        case "paste":
            let elID = parseLeadingElementID(rest)
            let strings = parseQuotedStrings(rest)
            guard var text = strings.first else {
                proseLines.append(rawLine)
                return nil
            }
            var submit = false
            if text.hasSuffix("\n") {
                submit = true
                text.removeLast()
            }
            if let elID {
                return .elementPaste(id: elID, text: text, submit: submit)
            }
            guard !text.isEmpty else { return submit ? .pressKey("return") : nil }
            return .paste(text: text, submit: submit)

        case "press", "key", "hotkey":
            if let elID = parseElementID(rest) {
                return .elementPress(id: elID)
            }
            let rawCombo = parseQuotedStrings(rest).first ?? rest
            let combo = rawCombo.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (try? MacToolContractValidator.validateKeyCombo(combo)) != nil else {
                proseLines.append(rawLine)
                return nil
            }
            return .pressKey(combo)

        case "hold":
            let key = (parseQuotedStrings(rest).first ?? rest).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let allowed: Set<String> = ["cmd", "command", "shift", "opt", "option", "alt", "ctrl", "control"]
            guard allowed.contains(key) else {
                proseLines.append(rawLine)
                return nil
            }
            return .holdKey(key)

        case "release":
            let key = (parseQuotedStrings(rest).first ?? rest).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let allowed: Set<String> = ["cmd", "command", "shift", "opt", "option", "alt", "ctrl", "control", "all"]
            guard allowed.contains(key) else {
                proseLines.append(rawLine)
                return nil
            }
            return .releaseKey(key)

        case "scroll":
            if let elID = parseLeadingElementID(rest) {
                let afterID = String(rest.dropFirst(1).drop(while: { $0.isNumber })).trimmingCharacters(in: .whitespaces)
                if let dir = Self.parseDirectionalScroll(afterID) {
                    return .elementScroll(id: elID, dx: dir.dx, dy: dir.dy)
                }
                let nums = parseNumbers(afterID)
                guard nums.count >= 2 else {
                    proseLines.append(rawLine)
                    return nil
                }
                return .elementScroll(
                    id: elID,
                    dx: max(-2000, min(2000, Int(nums[0].rounded()))),
                    dy: max(-2000, min(2000, Int(nums[1].rounded())))
                )
            }
            if let dir = Self.parseDirectionalScroll(rest) {
                return .scrollWindow(dx: dir.dx, dy: dir.dy)
            }
            let nums = parseNumbers(rest)
            guard nums.count >= 4 else {
                proseLines.append(rawLine)
                return nil
            }
            return .scroll(
                x: nums[0],
                y: nums[1],
                dx: max(-2000, min(2000, Int(nums[2].rounded()))),
                dy: max(-2000, min(2000, Int(nums[3].rounded())))
            )

        case "look", "screenshot", "capture":
            return .look

        case "note":
            let text = parseQuotedStrings(rest).first ?? rest
            let cleaned = ElementTextHygiene.clean(text, maxLength: 240)
            return cleaned.isEmpty ? nil : .note(cleaned)

        case "remember":
            let text = parseQuotedStrings(rest).first ?? rest
            let cleaned = ElementTextHygiene.clean(text, maxLength: 140)
            return cleaned.isEmpty ? nil : .remember(cleaned)

        case "box", "highlight":
            let label = parseQuotedStrings(rest).first
            let withoutQuotes = stripQuotedStrings(rest)
            if let elID = parseLeadingElementID(withoutQuotes) {
                return .drawElementBox(id: elID, label: label)
            }
            let nums = parseNumbers(withoutQuotes)
            guard nums.count >= 4 else {
                proseLines.append(rawLine)
                return nil
            }
            return .drawBox(x: nums[0], y: nums[1], w: max(12, nums[2]), h: max(12, nums[3]), label: label)

        case "arrow":
            let label = parseQuotedStrings(rest).first
            let nums = parseNumbers(stripQuotedStrings(rest))
            guard nums.count >= 4 else {
                proseLines.append(rawLine)
                return nil
            }
            return .drawArrow(x1: nums[0], y1: nums[1], x2: nums[2], y2: nums[3], label: label)

        case "step":
            let label = parseQuotedStrings(rest).first
            let withoutQuotes = stripQuotedStrings(rest).trimmingCharacters(in: .whitespacesAndNewlines)
            let tokens = withoutQuotes.split(whereSeparator: { $0.isWhitespace })
            guard let firstTok = tokens.first, let stepNum = Int(firstTok), stepNum >= 1, stepNum <= 99 else {
                proseLines.append(rawLine)
                return nil
            }
            let tail = tokens.dropFirst().joined(separator: " ")
            if let elID = parseLeadingElementID(tail) {
                return .drawElementStep(number: stepNum, id: elID, label: label)
            }
            let nums = parseNumbers(tail)
            guard nums.count >= 2 else {
                proseLines.append(rawLine)
                return nil
            }
            return .drawStep(number: stepNum, x: nums[0], y: nums[1], label: label)

        case "label":
            guard let text = parseQuotedStrings(rest).first, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                proseLines.append(rawLine)
                return nil
            }
            let nums = parseNumbers(stripQuotedStrings(rest))
            guard nums.count >= 2 else {
                proseLines.append(rawLine)
                return nil
            }
            return .drawLabel(x: nums[0], y: nums[1], text: text)

        case "clear":
            return .clearDrawings

        case "wait", "sleep":
            let nums = parseNumbers(rest)
            guard let ms = nums.first else { return nil }
            return .wait(milliseconds: max(50, min(10_000, Int(ms.rounded()))))

        case "say":
            if let text = parseOuterQuotedPayload(rest) {
                return .say(text)
            }
            return rest.isEmpty ? nil : .say(rest)

        case "done", "finish", "answer":
            if let text = parseOuterQuotedPayload(rest) {
                return .done(text)
            }
            return rest.isEmpty ? .done("Done.") : .done(rest)

        default:
            proseLines.append(rawLine)
            return nil
        }
    }

    private func looksLikeURL(_ s: String) -> Bool {
        let lower = s.lowercased()
        return lower.hasPrefix("https://") || lower.hasPrefix("http://") || lower.hasPrefix("mailto:")
    }

    private func parseElementID(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("#") else { return nil }
        let digits = trimmed.dropFirst().prefix(while: { $0.isNumber })
        guard !digits.isEmpty, let id = Int(digits), id > 0, id <= 10000 else { return nil }
        let rest = trimmed.dropFirst(1 + digits.count).trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? id : nil
    }

    private func parseLeadingElementID(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("#") else { return nil }
        let digits = trimmed.dropFirst().prefix(while: { $0.isNumber })
        guard !digits.isEmpty, let id = Int(digits), id > 0, id <= 10000 else { return nil }
        return id
    }

    private func stripQuotedStrings(_ text: String) -> String {
        let normalized = text
            .replacingOccurrences(of: "\u{201C}", with: "\"")
            .replacingOccurrences(of: "\u{201D}", with: "\"")
        var out = ""
        var inQuote = false
        var escaped = false
        for ch in normalized {
            if escaped {
                escaped = false
                continue
            }
            if ch == "\\" && inQuote {
                escaped = true
                continue
            }
            if ch == "\"" {
                inQuote.toggle()
                out.append(" ")
                continue
            }
            if !inQuote {
                out.append(ch)
            }
        }
        return out
    }

    /// Extracts the payload of a single-string command (`done`, `say`, `answer`) by matching
    /// only its outer opening and closing quote, preserving inner curly quotes (`“...”`) and
    /// nested quotes intact instead of truncating mid-sentence.
    private func parseOuterQuotedPayload(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, first == "\"" || first == "\u{201C}" else { return nil }
        let expectedClose: Character = (first == "\u{201C}") ? "\u{201D}" : "\""
        let afterOpen = trimmed.dropFirst()
        let inner: Substring
        if afterOpen.last == expectedClose, afterOpen.count >= 1 {
            inner = afterOpen.dropLast()
        } else {
            inner = afterOpen
        }
        return unescapeQuoted(inner)
    }

    private func unescapeQuoted(_ raw: Substring) -> String {
        var current = ""
        current.reserveCapacity(raw.count)
        var escaped = false
        for ch in raw {
            if escaped {
                switch ch {
                case "n": current.append("\n")
                case "t": current.append("\t")
                case "r": current.append("\r")
                case "\"": current.append("\"")
                case "\\": current.append("\\")
                default: current.append(ch)
                }
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else {
                current.append(ch)
            }
        }
        return current
    }

    private func parseQuotedStrings(_ text: String) -> [String] {
        var results: [String] = []
        var i = text.startIndex
        while i < text.endIndex {
            let opener = text[i]
            guard opener == "\"" || opener == "\u{201C}" else {
                i = text.index(after: i)
                continue
            }
            let closer: Character = (opener == "\u{201C}") ? "\u{201D}" : "\""
            i = text.index(after: i)
            var current = ""
            var escaped = false
            while i < text.endIndex {
                let ch = text[i]
                i = text.index(after: i)
                if escaped {
                    switch ch {
                    case "n": current.append("\n")
                    case "t": current.append("\t")
                    case "r": current.append("\r")
                    case "\"": current.append("\"")
                    case "\\": current.append("\\")
                    default: current.append(ch)
                    }
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == closer {
                    break
                } else {
                    current.append(ch)
                }
            }
            results.append(current)
        }
        return results
    }

    private static func parseDirectionalScroll(_ text: String) -> (dx: Int, dy: Int)? {
        let tokens = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
        guard let first = tokens.first?.lowercased() else { return nil }
        let amountRaw: Int?
        if tokens.count >= 2, let parsed = Double(tokens[1]) {
            amountRaw = max(1, min(2000, Int(abs(parsed).rounded())))
        } else {
            amountRaw = nil
        }
        switch first {
        case "down":
            return (0, amountRaw ?? 420)
        case "up":
            return (0, -(amountRaw ?? 420))
        case "left":
            return (-(amountRaw ?? 300), 0)
        case "right":
            return (amountRaw ?? 300, 0)
        default:
            return nil
        }
    }

    private func parseNumbers(_ text: String) -> [Double] {
        let cleaned = text
            .replacingOccurrences(of: "(", with: " ")
            .replacingOccurrences(of: ")", with: " ")
            .replacingOccurrences(of: ",", with: " ")
        return cleaned
            .split(whereSeparator: { $0.isWhitespace })
            .compactMap { Double($0) }
    }
}
