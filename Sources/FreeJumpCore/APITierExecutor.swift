import Foundation

public enum VettedAppleScriptTemplate: String, Codable, CaseIterable, Sendable {
    case finderOpenPath = "finder_open_path"
    case finderRevealPath = "finder_reveal_path"
    case finderSelectedFiles = "finder_selected_files"
    case mailUnreadCount = "mail_unread_count"
    case mailRecentMessages = "mail_recent_messages"
    case calendarTodayEvents = "calendar_today_events"
    case notesListTitles = "notes_list_titles"
    case notesReadNote = "notes_read_note"
    case remindersListOpen = "reminders_list_open"
    case safariFrontTabInfo = "safari_front_tab_info"
    case chromeFrontTabInfo = "chrome_front_tab_info"
    case systemAppearanceToggle = "system_appearance_toggle"

    public var isMutating: Bool {
        switch self {
        case .finderOpenPath, .finderRevealPath, .systemAppearanceToggle:
            return true
        case .finderSelectedFiles, .mailUnreadCount, .mailRecentMessages, .calendarTodayEvents,
             .notesListTitles, .notesReadNote, .remindersListOpen, .safariFrontTabInfo, .chromeFrontTabInfo:
            return false
        }
    }

    public var requiresPath: Bool {
        switch self {
        case .finderOpenPath, .finderRevealPath:
            return true
        case .finderSelectedFiles, .mailUnreadCount, .mailRecentMessages, .calendarTodayEvents,
             .notesListTitles, .notesReadNote, .remindersListOpen, .safariFrontTabInfo,
             .chromeFrontTabInfo, .systemAppearanceToggle:
            return false
        }
    }

    /// Renders a vetted AppleScript source using safe literal escaping.
    public func render(path: String?) throws -> String {
        switch self {
        case .finderOpenPath:
            guard let clean = Self.validatedPath(path) else {
                throw APITierError.invalidParameter("A valid local path is required.")
            }
            return #"tell application "Finder" to open POSIX file "\#(Self.escapeAppleScript(clean))""#
        case .finderRevealPath:
            guard let clean = Self.validatedPath(path) else {
                throw APITierError.invalidParameter("A valid local path is required.")
            }
            return #"tell application "Finder" to reveal POSIX file "\#(Self.escapeAppleScript(clean))""#
        case .finderSelectedFiles:
            return #"""
            tell application "Finder"
                set sel to selection
                set outLines to {}
                repeat with i in sel
                    set end of outLines to POSIX path of (i as alias)
                end repeat
                set AppleScript's text item delimiters to linefeed
                return outLines as text
            end tell
            """#
        case .mailUnreadCount:
            return #"tell application "Mail" to return unread count of inbox"#
        case .mailRecentMessages:
            return #"""
            tell application "Mail"
                set outLines to {}
                set totalCount to count of messages of inbox
                if totalCount is 0 then return "Inbox is empty (0 messages)."
                set cap to totalCount
                if cap > 10 then set cap to 10
                repeat with i from 1 to cap
                    set m to message i of inbox
                    set readMark to ""
                    if read status of m is false then set readMark to "[UNREAD] "
                    set end of outLines to (readMark & (sender of m) & " — " & (subject of m))
                end repeat
                set AppleScript's text item delimiters to linefeed
                return outLines as text
            end tell
            """#
        case .calendarTodayEvents:
            return #"""
            set todayStart to current date
            set time of todayStart to 0
            set todayEnd to todayStart + (24 * 60 * 60)
            tell application "Calendar"
                set outLines to {}
                repeat with c in calendars
                    set evts to (events of c whose start date ≥ todayStart and start date < todayEnd)
                    repeat with e in evts
                        set end of outLines to (summary of e)
                    end repeat
                end repeat
                set AppleScript's text item delimiters to linefeed
                return outLines as text
            end tell
            """#
        case .notesListTitles:
            return #"""
            tell application "Notes"
                set titleList to name of notes
                set AppleScript's text item delimiters to linefeed
                return titleList as text
            end tell
            """#
        case .notesReadNote:
            let query = (path ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty, query.count <= 200, !MacToolContractValidator.containsForbiddenScalar(query) else {
                throw APITierError.invalidParameter("Pass the note title in 'path'.")
            }
            return #"""
            tell application "Notes"
                set matches to (every note whose name contains "\#(Self.escapeAppleScript(query))")
                if (count of matches) is 0 then return "No matching note found"
                return plaintext of item 1 of matches
            end tell
            """#
        case .remindersListOpen:
            return #"""
            tell application "Reminders"
                set outLines to {}
                set itemsList to (reminders whose completed is false)
                set cap to count of itemsList
                if cap > 20 then set cap to 20
                repeat with i from 1 to cap
                    set end of outLines to (name of item i of itemsList)
                end repeat
                set AppleScript's text item delimiters to linefeed
                return outLines as text
            end tell
            """#
        case .safariFrontTabInfo:
            return #"""
            tell application "Safari"
                if (count of windows) is 0 then return "No open Safari window"
                return (name of current tab of front window) & linefeed & (URL of current tab of front window)
            end tell
            """#
        case .chromeFrontTabInfo:
            return #"""
            tell application "Google Chrome"
                if (count of windows) is 0 then return "No open Chrome window"
                return (title of active tab of front window) & linefeed & (URL of active tab of front window)
            end tell
            """#
        case .systemAppearanceToggle:
            return #"""
            tell application "System Events"
                tell appearance preferences
                    set dark mode to not dark mode
                    return "dark_mode=" & (dark mode as text)
                end tell
            end tell
            """#
        }
    }

    private static func validatedPath(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 1024,
              !MacToolContractValidator.containsForbiddenScalar(trimmed) else {
            return nil
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { return nil }
        return expanded
    }

    public static func escapeAppleScript(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }
}

public enum APITierError: Error, Equatable, Sendable {
    case shortcutNotAllowListed(String)
    case invalidParameter(String)
    case processFailed(Int32, String)
    case timedOut
    case unavailable(String)
}

public protocol ShortcutAllowListPreferences: AnyObject, Sendable {
    var allowedShortcuts: [String] { get set }
}

public final class UserDefaultsShortcutAllowListPreferences: ShortcutAllowListPreferences, @unchecked Sendable {
    public static let shared = UserDefaultsShortcutAllowListPreferences()
    public static let storageKey = "freejump.allowedShortcuts"

    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var allowedShortcuts: [String] {
        get {
            lock.lock()
            defer { lock.unlock() }
            return defaults.stringArray(forKey: Self.storageKey) ?? []
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            let cleaned = Array(Set(newValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()
            defaults.set(cleaned, forKey: Self.storageKey)
        }
    }

    public func isAllowed(_ name: String) -> Bool {
        let target = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return allowedShortcuts.contains { $0.lowercased() == target }
    }
}

public protocol APITierDriver: Sendable {
    func runShortcut(name: String, input: String?) async -> Result<String, APITierError>
    func runAppleScript(template: VettedAppleScriptTemplate, path: String?) async -> Result<String, APITierError>
    func callSafariMCP(toolName: String, arguments: [String: Any]) async -> Result<String, APITierError>
}

/// Runs Tier-1 structured macOS tools through isolated subprocesses with strict timeouts
/// (`/usr/bin/shortcuts`, `/usr/bin/osascript`, and `/System/Cryptexes/App/usr/bin/safaridriver --mcp`).
/// Running `osascript` in its own subprocess guarantees zero secondary-thread Apple Event stalls.
public actor LiveAPITierDriver: APITierDriver {
    public static let shared = LiveAPITierDriver()
    public static let maxOutputBytes = 8192
    public static let defaultTimeoutSeconds: TimeInterval = 10.0

    private let shortcutsPreferences: any ShortcutAllowListPreferences

    public init(shortcutsPreferences: any ShortcutAllowListPreferences = UserDefaultsShortcutAllowListPreferences.shared) {
        self.shortcutsPreferences = shortcutsPreferences
    }

    public func runShortcut(name: String, input: String?) async -> Result<String, APITierError> {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              shortcutsPreferences.allowedShortcuts.contains(where: { $0.lowercased() == trimmed.lowercased() }) else {
            return .failure(.shortcutNotAllowListed(trimmed))
        }
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/shortcuts") else {
            return .failure(.unavailable("macOS Shortcuts CLI (/usr/bin/shortcuts) is unavailable."))
        }

        var args = ["run", trimmed]
        var tempURL: URL? = nil
        if let input, !input.isEmpty {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("fj-shortcut-\(UUID().uuidString).txt")
            try? input.data(using: .utf8)?.write(to: url, options: .atomic)
            tempURL = url
            args += ["--input-path", url.path]
        }
        defer {
            if let tempURL { try? FileManager.default.removeItem(at: tempURL) }
        }
        return runSubprocess(executable: "/usr/bin/shortcuts", arguments: args, stdinData: nil, timeout: Self.defaultTimeoutSeconds)
    }

    public func runAppleScript(template: VettedAppleScriptTemplate, path: String?) async -> Result<String, APITierError> {
        let source: String
        do {
            source = try template.render(path: path)
        } catch let err as APITierError {
            return .failure(err)
        } catch {
            return .failure(.invalidParameter("Invalid template parameter."))
        }
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/osascript") else {
            return .failure(.unavailable("/usr/bin/osascript is unavailable."))
        }
        return runSubprocess(executable: "/usr/bin/osascript", arguments: ["-e", source], stdinData: nil, timeout: Self.defaultTimeoutSeconds)
    }

    public func callSafariMCP(toolName: String, arguments: [String: Any]) async -> Result<String, APITierError> {
        let safariDriverPath = "/System/Cryptexes/App/usr/bin/safaridriver"
        guard FileManager.default.isExecutableFile(atPath: safariDriverPath) else {
            return .failure(.unavailable("safaridriver --mcp is unavailable on this macOS version."))
        }
        let initMsg: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": [
                "protocolVersion": "2024-11-05",
                "capabilities": [String: Any](),
                "clientInfo": ["name": "freejump", "version": "0.7.26"]
            ]
        ]
        let initializedMsg: [String: Any] = [
            "jsonrpc": "2.0",
            "method": "notifications/initialized",
            "params": [String: Any]()
        ]
        let callMsg: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 2,
            "method": "tools/call",
            "params": [
                "name": toolName,
                "arguments": arguments
            ]
        ]
        var lines: [String] = []
        for obj in [initMsg, initializedMsg, callMsg] {
            guard let data = try? JSONSerialization.data(withJSONObject: obj),
                  let str = String(data: data, encoding: .utf8) else {
                return .failure(.invalidParameter("Could not encode Safari MCP request."))
            }
            lines.append(str)
        }
        let payload = (lines.joined(separator: "\n") + "\n").data(using: .utf8)
        let result = runSubprocess(
            executable: safariDriverPath,
            arguments: ["--mcp"],
            stdinData: payload,
            timeout: 12.0,
            waitForJSONRPCID: 2
        )
        switch result {
        case .success(let raw):
            for line in raw.split(separator: "\n") {
                guard let data = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      (obj["id"] as? Int) == 2 else {
                    continue
                }
                if let errObj = obj["error"] as? [String: Any],
                   let msg = errObj["message"] as? String {
                    return .failure(.processFailed(-1, String(msg.prefix(400))))
                }
                if let resObj = obj["result"],
                   let resData = try? JSONSerialization.data(withJSONObject: resObj),
                   let resText = String(data: resData, encoding: .utf8) {
                    return .success(String(resText.prefix(Self.maxOutputBytes)))
                }
            }
            return .success(String(raw.prefix(Self.maxOutputBytes)))
        case .failure(let err):
            return .failure(err)
        }
    }

    private func runSubprocess(
        executable: String,
        arguments: [String],
        stdinData: Data?,
        timeout: TimeInterval,
        waitForJSONRPCID: Int? = nil
    ) -> Result<String, APITierError> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdinPipe = Pipe()
        if stdinData != nil {
            process.standardInput = stdinPipe
        }

        do {
            try process.run()
        } catch {
            return .failure(.unavailable("Failed to launch \(executable): \(error.localizedDescription)"))
        }

        if let stdinData {
            stdinPipe.fileHandleForWriting.write(stdinData)
            if waitForJSONRPCID == nil {
                try? stdinPipe.fileHandleForWriting.close()
            }
        }

        let deadline = Date().addingTimeInterval(timeout)
        var collected = Data()
        while process.isRunning && Date() < deadline {
            if let targetID = waitForJSONRPCID {
                let chunk = stdoutPipe.fileHandleForReading.availableData
                if !chunk.isEmpty {
                    collected.append(chunk)
                    if let text = String(data: collected, encoding: .utf8),
                       text.contains("\"id\":\(targetID)") || text.contains("\"id\": \(targetID)") {
                        try? stdinPipe.fileHandleForWriting.close()
                        process.terminate()
                        break
                    }
                }
            }
            Thread.sleep(forTimeInterval: 0.05)
        }

        if process.isRunning {
            process.terminate()
            Thread.sleep(forTimeInterval: 0.1)
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
            if waitForJSONRPCID == nil {
                return .failure(.timedOut)
            }
        }

        let rest = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        if !rest.isEmpty { collected.append(rest) }
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        let outText = String((String(data: collected, encoding: .utf8) ?? "").prefix(Self.maxOutputBytes))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let errText = String((String(data: errData, encoding: .utf8) ?? "").prefix(512))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if waitForJSONRPCID != nil, !outText.isEmpty {
            return .success(outText)
        }
        guard process.terminationStatus == 0 else {
            return .failure(.processFailed(process.terminationStatus, errText.isEmpty ? outText : errText))
        }
        return .success(outText)
    }
}
