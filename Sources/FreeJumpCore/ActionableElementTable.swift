import Foundation

public enum ElementActionKind: Equatable, Sendable {
    case press
    case focus
    case type(text: String, submit: Bool)
    case paste(text: String, submit: Bool)
    case secondaryAction(name: String)
}

/// Overlay layer tag so top-most controls (open menu, popover, sheet, dialog)
/// are listed first and prioritized over controls behind them with the same name.
public enum ElementOverlayLayer: String, Codable, Equatable, Sendable {
    case menu
    case popover
    case sheet
    case dialog
}

/// Cleans untrusted Accessibility strings for both prompts and safety matching.
/// Drops invisible Unicode format characters (`Cf` — e.g. zero-width spaces, soft hyphens,
/// bidi marks) instead of replacing them with spaces, so `"Se\u{200B}nd"` reads as `"Send"`.
public enum ElementTextHygiene {
    public static func clean(_ raw: String?, maxLength: Int = 200) -> String {
        guard let raw, !raw.isEmpty else { return "" }
        var filtered = String()
        filtered.reserveCapacity(raw.count)
        for scalar in raw.unicodeScalars {
            if scalar.properties.generalCategory == .format {
                continue
            }
            if scalar.properties.isWhitespace {
                filtered.append(" ")
            } else if CharacterSet.controlCharacters.contains(scalar) {
                filtered.append(" ")
            } else {
                filtered.unicodeScalars.append(scalar)
            }
        }
        let collapsed = filtered
            .split(whereSeparator: { $0 == " " })
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return "" }
        if collapsed.count <= maxLength {
            return collapsed
        }
        return String(collapsed.prefix(maxLength))
    }
}

/// A single actionable UI element discovered from the frontmost macOS window.
/// Coordinates (`centerX`, `centerY`, `width`, `height`) are in Quartz global logical points.
public struct ActionableElement: Equatable, Sendable {
    public let id: Int
    public let role: String
    public let label: String
    public let value: String?
    public let centerX: Double
    public let centerY: Double
    public let width: Double
    public let height: Double
    public let enabled: Bool
    public let layer: ElementOverlayLayer?
    public let placeholder: String?
    public let help: String?
    public let dialogContext: String?
    public let isFocused: Bool
    public let secondaryActions: [String]
    public let visibilityPercent: Int?

    public init(
        id: Int,
        role: String,
        label: String,
        value: String? = nil,
        centerX: Double,
        centerY: Double,
        width: Double,
        height: Double,
        enabled: Bool = true,
        layer: ElementOverlayLayer? = nil,
        placeholder: String? = nil,
        help: String? = nil,
        dialogContext: String? = nil,
        isFocused: Bool = false,
        secondaryActions: [String] = [],
        visibilityPercent: Int? = nil
    ) {
        self.id = id
        self.role = role
        self.label = label
        self.value = value
        self.centerX = centerX
        self.centerY = centerY
        self.width = width
        self.height = height
        self.enabled = enabled
        self.layer = layer
        self.placeholder = placeholder
        self.help = help
        self.dialogContext = dialogContext
        self.isFocused = isFocused
        self.secondaryActions = secondaryActions
        self.visibilityPercent = visibilityPercent
    }

    public var shortRole: String {
        switch role {
        case "AXButton": return "button"
        case "AXTextField": return "field"
        case "AXSearchField": return "search"
        case "AXTextArea": return "textarea"
        case "AXComboBox": return "combobox"
        case "AXLink": return "link"
        case "AXMenuItem": return "menu"
        case "AXMenuButton": return "menubutton"
        case "AXCheckBox": return "checkbox"
        case "AXRadioButton": return "radio"
        case "AXPopUpButton": return "popup"
        case "AXTab": return "tab"
        case "AXCell": return "cell"
        case "AXRow": return "row"
        case "AXDisclosureTriangle": return "disclosure"
        case "AXSlider": return "slider"
        case "AXIncrementor": return "stepper"
        default:
            return role.replacingOccurrences(of: "AX", with: "").lowercased()
        }
    }

    /// Signature used for token-saving AX diff comparisons (ignores transient `id`).
    public func contentSignature() -> String {
        let roundedX = Int(centerX.rounded())
        let roundedY = Int(centerY.rounded())
        let act = secondaryActions.joined(separator: ",")
        return "\(role)|\(label)|\(value ?? "")|\(enabled)|\(layer?.rawValue ?? "")|\(isFocused)|\(roundedX),\(roundedY)|\(act)"
    }

    /// Re-verifies a cached element against its live AX properties before dispatch (`stale_target` guard).
    public func matchesLive(
        role liveRole: String,
        label liveLabel: String,
        centerX liveCenterX: Double,
        centerY liveCenterY: Double,
        width liveWidth: Double,
        height liveHeight: Double,
        centerTolerance: Double = 24,
        sizeTolerance: Double = 32
    ) -> Bool {
        guard liveRole == role else { return false }
        let normExpected = ElementTextHygiene.clean(label).lowercased()
        let normLive = ElementTextHygiene.clean(liveLabel).lowercased()
        guard normExpected == normLive else { return false }
        guard abs(liveCenterX - centerX) <= centerTolerance,
              abs(liveCenterY - centerY) <= centerTolerance else {
            return false
        }
        guard abs(liveWidth - width) <= sizeTolerance,
              abs(liveHeight - height) <= sizeTolerance else {
            return false
        }
        return true
    }

    public func formattedPromptLine(mapping: ScreenMapping? = nil, includeCoordinates: Bool = true) -> String {
        var line = "#\(id) \(shortRole)"
        if !label.isEmpty {
            let escaped = ElementTextHygiene.clean(label, maxLength: 60)
                .replacingOccurrences(of: "\"", with: "'")
            line += " \"\(escaped)\""
        } else if let placeholder = placeholder, !placeholder.isEmpty {
            let escaped = ElementTextHygiene.clean(placeholder, maxLength: 50)
                .replacingOccurrences(of: "\"", with: "'")
            line += " placeholder=\"\(escaped)\""
        }
        if includeCoordinates {
            let coord: String
            if let mapping, let shot = mapping.toShot(globalX: centerX, globalY: centerY) {
                coord = "[\(shot.x), \(shot.y)]"
            } else {
                coord = "[\(Int(centerX.rounded())), \(Int(centerY.rounded()))]"
            }
            line += " \(coord)"
        }
        if let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
           !value.isEmpty,
           value != label {
            let escaped = ElementTextHygiene.clean(value, maxLength: 40)
                .replacingOccurrences(of: "\"", with: "'")
            line += " val=\"\(escaped)\""
        }
        if isFocused {
            line += " (focused)"
        }
        if !enabled {
            line += " (disabled)"
        }
        if let layer {
            line += " (in open \(layer.rawValue))"
        }
        if let visibilityPercent, visibilityPercent < 100 {
            line += " (partial \(visibilityPercent)%)"
        }
        if !secondaryActions.isEmpty {
            line += " actions=[\(secondaryActions.prefix(4).joined(separator: ","))]"
        }
        return line
    }
}

/// Numbered table of actionable Accessibility elements in the frontmost window.
/// Combines FreeFall's layer-ordered `#N` table with Skydive `@oai/cua` diffing and stale-target verification.
public struct ActionableElementSnapshot: Equatable, Sendable {
    public static let actionableRoles: Set<String> = [
        "AXButton",
        "AXTextField",
        "AXSearchField",
        "AXTextArea",
        "AXComboBox",
        "AXLink",
        "AXMenuItem",
        "AXMenuButton",
        "AXCheckBox",
        "AXRadioButton",
        "AXPopUpButton",
        "AXTab",
        "AXCell",
        "AXRow",
        "AXDisclosureTriangle",
        "AXSlider",
        "AXIncrementor"
    ]

    public let tableID: String
    public let appName: String
    public let windowTitle: String
    public let elements: [ActionableElement]
    public let truncated: Bool
    public let focusedElementSummary: String?

    public init(
        tableID: String = String(UUID().uuidString.prefix(8)).lowercased(),
        appName: String,
        windowTitle: String,
        elements: [ActionableElement],
        truncated: Bool = false,
        focusedElementSummary: String? = nil
    ) {
        self.tableID = tableID
        self.appName = appName
        self.windowTitle = windowTitle
        self.elements = elements
        self.truncated = truncated
        self.focusedElementSummary = focusedElementSummary
    }

    public func element(id: Int) -> ActionableElement? {
        elements.first { $0.id == id }
    }

    /// Formats a compact numbered table for the LLM prompt.
    /// Uses screenshot pixel coordinates when `mapping` is provided and filters out off-screen items.
    public func promptTable(mapping: ScreenMapping? = nil, includeCoordinates: Bool = true) -> String {
        let visible = visibleElements(mapping: mapping)
        guard !visible.isEmpty else { return "" }
        var lines: [String] = []
        lines.reserveCapacity(visible.count + 1)
        for el in visible {
            lines.append(el.formattedPromptLine(mapping: mapping, includeCoordinates: includeCoordinates))
        }
        if truncated {
            lines.append("... (truncated)")
        }
        return lines.joined(separator: "\n")
    }

    /// Token-saving AX diff format inspired by `@oai/cua`.
    /// Falls back to full `promptTable(mapping:includeCoordinates:)` if app/window changed or diff exceeds 70% of the full table.
    public func promptDiff(from previous: ActionableElementSnapshot?, mapping: ScreenMapping? = nil, includeCoordinates: Bool = true) -> String {
        guard let previous,
              previous.appName == appName,
              previous.windowTitle == windowTitle else {
            return promptTable(mapping: mapping, includeCoordinates: includeCoordinates)
        }

        let currentVisible = visibleElements(mapping: mapping)
        let prevVisible = previous.visibleElements(mapping: mapping)
        if currentVisible.isEmpty && prevVisible.isEmpty {
            return ""
        }

        let prevByID = Dictionary(uniqueKeysWithValues: prevVisible.map { ($0.id, $0) })
        let currByID = Dictionary(uniqueKeysWithValues: currentVisible.map { ($0.id, $0) })

        var added: [String] = []
        var changed: [String] = []
        var removed: [Int] = []

        for el in currentVisible {
            guard let old = prevByID[el.id] else {
                added.append("+ " + el.formattedPromptLine(mapping: mapping, includeCoordinates: includeCoordinates))
                continue
            }
            if old.contentSignature() != el.contentSignature() {
                changed.append("~ " + el.formattedPromptLine(mapping: mapping, includeCoordinates: includeCoordinates))
            }
        }
        for old in prevVisible where currByID[old.id] == nil {
            removed.append(old.id)
        }

        if added.isEmpty && changed.isEmpty && removed.isEmpty {
            return "AX elements unchanged (\(currentVisible.count) items; table \(tableID))."
        }

        var diffLines: [String] = ["AX diff (table \(tableID), \(currentVisible.count) items):"]
        diffLines.append(contentsOf: added)
        diffLines.append(contentsOf: changed)
        if !removed.isEmpty {
            let list = removed.prefix(20).map { "#\($0)" }.joined(separator: ", ")
            diffLines.append("- removed: \(list)\(removed.count > 20 ? " ..." : "")")
        }

        let diffText = diffLines.joined(separator: "\n")
        let fullText = promptTable(mapping: mapping, includeCoordinates: includeCoordinates)
        if !fullText.isEmpty && diffText.count > Int(Double(fullText.count) * 0.7) {
            return fullText
        }
        return diffText
    }

    public func visibleElements(mapping: ScreenMapping?) -> [ActionableElement] {
        guard let mapping else { return elements }
        return elements.filter { el in
            mapping.toShot(globalX: el.centerX, globalY: el.centerY) != nil
        }
    }
}
