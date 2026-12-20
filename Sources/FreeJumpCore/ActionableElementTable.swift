import Foundation

public enum ElementActionKind: Equatable, Sendable {
    case press
    case focus
    case type(text: String, submit: Bool)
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

    public init(
        id: Int,
        role: String,
        label: String,
        value: String? = nil,
        centerX: Double,
        centerY: Double,
        width: Double,
        height: Double,
        enabled: Bool = true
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
        case "AXCheckBox": return "checkbox"
        case "AXRadioButton": return "radio"
        case "AXPopUpButton": return "popup"
        case "AXTab": return "tab"
        case "AXCell": return "cell"
        case "AXRow": return "row"
        case "AXDisclosureTriangle": return "disclosure"
        default:
            return role.replacingOccurrences(of: "AX", with: "").lowercased()
        }
    }
}

/// Numbered table of actionable Accessibility elements in the frontmost window.
/// Inspired by FreeFall's element table (`#1 button "Search" [412, 84]`).
public struct ActionableElementSnapshot: Equatable, Sendable {
    public static let actionableRoles: Set<String> = [
        "AXButton",
        "AXTextField",
        "AXSearchField",
        "AXTextArea",
        "AXComboBox",
        "AXLink",
        "AXMenuItem",
        "AXCheckBox",
        "AXRadioButton",
        "AXPopUpButton",
        "AXTab",
        "AXCell",
        "AXRow",
        "AXDisclosureTriangle"
    ]

    public let appName: String
    public let windowTitle: String
    public let elements: [ActionableElement]
    public let truncated: Bool

    public init(
        appName: String,
        windowTitle: String,
        elements: [ActionableElement],
        truncated: Bool = false
    ) {
        self.appName = appName
        self.windowTitle = windowTitle
        self.elements = elements
        self.truncated = truncated
    }

    public func element(id: Int) -> ActionableElement? {
        elements.first { $0.id == id }
    }

    /// Formats a compact numbered table for the LLM prompt.
    /// Uses screenshot pixel coordinates when `mapping` is provided so numbers align with the attached image.
    public func promptTable(mapping: ScreenMapping? = nil) -> String {
        guard !elements.isEmpty else { return "" }
        var lines: [String] = []
        lines.reserveCapacity(elements.count + 1)
        for el in elements {
            let coord: String
            if let mapping, let shot = mapping.toShot(globalX: el.centerX, globalY: el.centerY) {
                coord = "[\(shot.x), \(shot.y)]"
            } else {
                coord = "[\(Int(el.centerX.rounded())), \(Int(el.centerY.rounded()))]"
            }
            var line = "#\(el.id) \(el.shortRole)"
            if !el.label.isEmpty {
                let escaped = el.label
                    .replacingOccurrences(of: "\"", with: "'")
                    .prefix(60)
                line += " \"\(escaped)\""
            }
            line += " \(coord)"
            if let value = el.value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                let escaped = value
                    .replacingOccurrences(of: "\"", with: "'")
                    .prefix(40)
                line += " val=\"\(escaped)\""
            }
            if !el.enabled {
                line += " (disabled)"
            }
            lines.append(line)
        }
        if truncated {
            lines.append("... (truncated)")
        }
        return lines.joined(separator: "\n")
    }
}
