import Foundation

public enum MacToolName: String, CaseIterable, Codable, Sendable {
    case listScopedWindows = "list_scoped_windows"
    case readWindow = "read_window"
    case focusWindow = "focus_window"
    case press = "press"
    case setValue = "set_value"

    public var isMutating: Bool {
        switch self {
        case .listScopedWindows, .readWindow:
            return false
        case .focusWindow, .press, .setValue:
            return true
        }
    }

    public var inputSchema: [String: Any] {
        switch self {
        case .listScopedWindows:
            return [
                "type": "object",
                "additionalProperties": false,
                "properties": [:],
                "required": []
            ]
        case .readWindow, .focusWindow:
            return [
                "type": "object",
                "additionalProperties": false,
                "properties": [
                    "window_ref": [
                        "type": "string",
                        "pattern": "^win_[a-zA-Z0-9_-]{8,64}$",
                        "maxLength": 72
                    ]
                ],
                "required": ["window_ref"]
            ]
        case .press:
            return [
                "type": "object",
                "additionalProperties": false,
                "properties": [
                    "element_ref": [
                        "type": "string",
                        "pattern": "^el_[a-zA-Z0-9_-]{8,64}$",
                        "maxLength": 72
                    ]
                ],
                "required": ["element_ref"]
            ]
        case .setValue:
            return [
                "type": "object",
                "additionalProperties": false,
                "properties": [
                    "element_ref": [
                        "type": "string",
                        "pattern": "^el_[a-zA-Z0-9_-]{8,64}$",
                        "maxLength": 72
                    ],
                    "text": [
                        "type": "string",
                        "minLength": 1,
                        "maxLength": 4096
                    ]
                ],
                "required": ["element_ref", "text"]
            ]
        }
    }

    public var description: String {
        switch self {
        case .listScopedWindows:
            return "List windows explicitly granted to the active FreeJump session."
        case .readWindow:
            return "Read a bounded Accessibility snapshot of a scoped window."
        case .focusWindow:
            return "Bring a scoped window to the front (requires explicit user confirmation)."
        case .press:
            return "Press an element ref via Accessibility (requires explicit user confirmation)."
        case .setValue:
            return "Set text on a non-secure element ref via Accessibility (requires explicit user confirmation)."
        }
    }
}

public enum ValidatedMacToolCall: Equatable, Sendable {
    case listScopedWindows
    case readWindow(windowRef: String)
    case focusWindow(windowRef: String)
    case press(elementRef: String)
    case setValue(elementRef: String, text: String)

    public var name: MacToolName {
        switch self {
        case .listScopedWindows: return .listScopedWindows
        case .readWindow: return .readWindow
        case .focusWindow: return .focusWindow
        case .press: return .press
        case .setValue: return .setValue
        }
    }

    public var isMutating: Bool { name.isMutating }

    public var canonicalArgumentsDigest: String {
        switch self {
        case .listScopedWindows: return "{}"
        case .readWindow(let ref): return "window_ref=\(ref)"
        case .focusWindow(let ref): return "window_ref=\(ref)"
        case .press(let ref): return "element_ref=\(ref)"
        case .setValue(let ref, let text): return "element_ref=\(ref)|text=\(text)"
        }
    }
}

public enum MacToolContractError: String, Error, Equatable, Sendable {
    case unknownTool = "unknown_tool"
    case invalidArguments = "invalid_arguments"
    case unexpectedField = "unexpected_field"
    case missingRequiredField = "missing_required_field"
    case invalidRefFormat = "invalid_ref_format"
    case textTooLong = "text_too_long"
    case emptyText = "empty_text"
    case forbiddenCharacters = "forbidden_characters"
}

public enum MacToolContractValidator {
    public static let maxTextBytes = 4096

    public static func validate(toolName: String, arguments: [String: Any]) throws -> ValidatedMacToolCall {
        guard let tool = MacToolName(rawValue: toolName) else {
            throw MacToolContractError.unknownTool
        }

        switch tool {
        case .listScopedWindows:
            if !arguments.isEmpty {
                throw MacToolContractError.unexpectedField
            }
            return .listScopedWindows

        case .readWindow, .focusWindow:
            let allowed = Set(["window_ref"])
            if !Set(arguments.keys).isSubset(of: allowed) {
                throw MacToolContractError.unexpectedField
            }
            guard let ref = arguments["window_ref"] as? String else {
                throw MacToolContractError.missingRequiredField
            }
            try validateRef(ref, prefix: "win_")
            return tool == .readWindow ? .readWindow(windowRef: ref) : .focusWindow(windowRef: ref)

        case .press:
            let allowed = Set(["element_ref"])
            if !Set(arguments.keys).isSubset(of: allowed) {
                throw MacToolContractError.unexpectedField
            }
            guard let ref = arguments["element_ref"] as? String else {
                throw MacToolContractError.missingRequiredField
            }
            try validateRef(ref, prefix: "el_")
            return .press(elementRef: ref)

        case .setValue:
            let allowed = Set(["element_ref", "text"])
            if !Set(arguments.keys).isSubset(of: allowed) {
                throw MacToolContractError.unexpectedField
            }
            guard let ref = arguments["element_ref"] as? String,
                  let text = arguments["text"] as? String else {
                throw MacToolContractError.missingRequiredField
            }
            try validateRef(ref, prefix: "el_")
            try validateText(text)
            return .setValue(elementRef: ref, text: text)
        }
    }

    public static func validateRef(_ ref: String, prefix: String) throws {
        guard !containsForbiddenScalar(ref),
              ref.hasPrefix(prefix),
              ref.utf8.count <= 72,
              ref.range(of: "^\(prefix)[a-zA-Z0-9_-]{8,64}$", options: .regularExpression) != nil else {
            throw MacToolContractError.invalidRefFormat
        }
    }

    public static func validateText(_ text: String) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MacToolContractError.emptyText
        }
        guard text.utf8.count <= maxTextBytes else {
            throw MacToolContractError.textTooLong
        }
        guard !containsForbiddenScalar(text) else {
            throw MacToolContractError.forbiddenCharacters
        }
    }

    public static func containsForbiddenScalar(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            // Reject bidirectional override/isolate controls that can spoof visual confirmation cards.
            if (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value) {
                return true
            }
            // Reject control characters except LF (10) and TAB (9).
            if CharacterSet.controlCharacters.contains(scalar) && scalar.value != 10 && scalar.value != 9 {
                return true
            }
        }
        return false
    }

    public static func toolDefinitions() -> [[String: Any]] {
        MacToolName.allCases.map { tool in
            [
                "name": tool.rawValue,
                "description": tool.description,
                "inputSchema": tool.inputSchema
            ]
        }
    }
}
