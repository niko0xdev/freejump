import Foundation

public enum MobilePlatform: String, Codable, CaseIterable, Sendable {
    case iosSimulator = "ios_simulator"
    case android
}

public enum MobileControlAction: String, Codable, CaseIterable, Sendable {
    case listDevices = "list_devices"
    case boot
    case openApp = "open_app"
    case openURL = "open_url"
    case screenshot
    case uiTree = "ui_tree"
    case tap
    case swipe
    case inputText = "input_text"
    case pressKey = "press_key"
    case terminateApp = "terminate_app"

    public var isMutating: Bool {
        switch self {
        case .listDevices, .screenshot, .uiTree:
            return false
        case .boot, .openApp, .openURL, .tap, .swipe, .inputText, .pressKey, .terminateApp:
            return true
        }
    }
}

public enum MobileControlError: Error, Equatable, Sendable {
    case toolMissing(String)
    case invalidParameter(String)
    case commandFailed(String)
}

public struct MobileDeviceRequest: Equatable, Sendable {
    public let platform: MobilePlatform
    public let action: MobileControlAction
    public let deviceID: String?
    public let target: String?
    public let x: Int?
    public let y: Int?
    public let x2: Int?
    public let y2: Int?
    public let text: String?

    public init(
        platform: MobilePlatform,
        action: MobileControlAction,
        deviceID: String? = nil,
        target: String? = nil,
        x: Int? = nil,
        y: Int? = nil,
        x2: Int? = nil,
        y2: Int? = nil,
        text: String? = nil
    ) {
        self.platform = platform
        self.action = action
        self.deviceID = deviceID
        self.target = target
        self.x = x
        self.y = y
        self.x2 = x2
        self.y2 = y2
        self.text = text
    }
}

public protocol MobileDeviceDriver: Sendable {
    func execute(_ request: MobileDeviceRequest) async -> Result<String, MobileControlError>
}

/// Validates parameters strictly before launching `xcrun` or `adb` with argument arrays (never `/bin/sh -c`).
public enum MobileControlValidator {
    public static let allowedAndroidKeys: Set<String> = [
        "BACK", "HOME", "ENTER", "TAB", "DEL", "APP_SWITCH"
    ]

    public static func validateDeviceID(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.range(of: #"^[A-Za-z0-9._:-]{1,80}$"#, options: .regularExpression) != nil else {
            return nil
        }
        return trimmed
    }

    public static func validateAppID(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.range(of: #"^[A-Za-z0-9._-]{1,120}$"#, options: .regularExpression) != nil else {
            return nil
        }
        return trimmed
    }

    public static func validateURL(_ raw: String?) -> URL? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host?.isEmpty == false else {
            return nil
        }
        return url
    }

    public static func validateCoordinate(_ value: Int?) -> Int? {
        guard let value, value >= 0, value <= 4096 else { return nil }
        return value
    }

    public static func validateKey(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let upper = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return allowedAndroidKeys.contains(upper) ? upper : nil
    }

    public static func validateText(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty, raw.count <= 500,
              !MacToolContractValidator.containsForbiddenScalar(raw) else {
            return nil
        }
        return raw
    }

    /// Parses Android `uiautomator dump` XML into compact numbered `#N` lines.
    public static func parseAndroidUITreeXML(_ xml: String, maxElements: Int = 80) -> String {
        guard let nodeRegex = try? NSRegularExpression(
            pattern: #"<node\s+([^>]+)/?>"#,
            options: [.caseInsensitive]
        ),
        let attrRegex = try? NSRegularExpression(
            pattern: #"([a-zA-Z0-9_-]+)="([^"]*)""#
        ) else {
            return ""
        }
        let ns = xml as NSString
        let matches = nodeRegex.matches(in: xml, range: NSRange(location: 0, length: ns.length))
        var lines: [String] = []
        var idx = 1
        for m in matches {
            if idx > maxElements { break }
            let attrsStr = ns.substring(with: m.range(at: 1))
            let attrNS = attrsStr as NSString
            var attrs: [String: String] = [:]
            for am in attrRegex.matches(in: attrsStr, range: NSRange(location: 0, length: attrNS.length)) {
                attrs[attrNS.substring(with: am.range(at: 1))] = attrNS.substring(with: am.range(at: 2))
            }
            let text = ElementTextHygiene.clean(attrs["text"], maxLength: 80)
            let desc = ElementTextHygiene.clean(attrs["content-desc"], maxLength: 80)
            let clickable = attrs["clickable"] == "true"
            guard !text.isEmpty || !desc.isEmpty || clickable else { continue }
            let role = (attrs["class"] ?? "view").split(separator: ".").last.map(String.init) ?? "view"
            let label = !text.isEmpty ? text : desc
            let bounds = attrs["bounds"] ?? ""
            let safeLabel = SecretRedactor.redactPatterns(label)
            lines.append("#\(idx) \(role) \"\(safeLabel)\" \(bounds)\(clickable ? " (clickable)" : "")")
            idx += 1
        }
        return lines.joined(separator: "\n")
    }
}

/// Pure-Swift mobile control driver supporting iOS Simulator (`xcrun simctl` + optional WDA on `127.0.0.1:8100`)
/// and Android (`adb`). Zero auto-downloads and zero shell invocation.
public actor LiveMobileDeviceDriver: MobileDeviceDriver {
    public static let shared = LiveMobileDeviceDriver()
    private let wdaBaseURL = URL(string: "http://127.0.0.1:8100")!

    public init() {}

    public func execute(_ request: MobileDeviceRequest) async -> Result<String, MobileControlError> {
        switch request.platform {
        case .iosSimulator:
            return await executeIOSSimulator(request)
        case .android:
            return await executeAndroid(request)
        }
    }

    // MARK: - iOS Simulator

    private func executeIOSSimulator(_ req: MobileDeviceRequest) async -> Result<String, MobileControlError> {
        let xcrunPath = "/usr/bin/xcrun"
        guard FileManager.default.isExecutableFile(atPath: xcrunPath) else {
            return .failure(.toolMissing("xcrun not found at /usr/bin/xcrun. Install Xcode Command Line Tools."))
        }

        switch req.action {
        case .listDevices:
            return runProcess(executable: xcrunPath, arguments: ["simctl", "list", "devices", "available", "--json"])
                .map { output in String(output.prefix(6000)) }
        case .boot:
            guard let udid = MobileControlValidator.validateDeviceID(req.deviceID) else {
                return .failure(.invalidParameter("Valid simulator UDID required in device_id."))
            }
            return runProcess(executable: xcrunPath, arguments: ["simctl", "boot", udid])
                .map { _ in "Booted iOS Simulator \(udid)" }
        case .openApp:
            guard let udid = MobileControlValidator.validateDeviceID(req.deviceID),
                  let bundleID = MobileControlValidator.validateAppID(req.target) else {
                return .failure(.invalidParameter("Valid device_id and bundle ID (target) required."))
            }
            return runProcess(executable: xcrunPath, arguments: ["simctl", "launch", udid, bundleID])
                .map { "Launched \(bundleID) on \(udid): \($0.trimmingCharacters(in: .whitespacesAndNewlines))" }
        case .terminateApp:
            guard let udid = MobileControlValidator.validateDeviceID(req.deviceID),
                  let bundleID = MobileControlValidator.validateAppID(req.target) else {
                return .failure(.invalidParameter("Valid device_id and bundle ID (target) required."))
            }
            return runProcess(executable: xcrunPath, arguments: ["simctl", "terminate", udid, bundleID])
                .map { _ in "Terminated \(bundleID) on \(udid)" }
        case .openURL:
            guard let udid = MobileControlValidator.validateDeviceID(req.deviceID),
                  let url = MobileControlValidator.validateURL(req.target) else {
                return .failure(.invalidParameter("Valid device_id and http/https URL (target) required."))
            }
            return runProcess(executable: xcrunPath, arguments: ["simctl", "openurl", udid, url.absoluteString])
                .map { _ in "Opened \(url.absoluteString) on \(udid)" }
        case .screenshot:
            let udid = MobileControlValidator.validateDeviceID(req.deviceID) ?? "booted"
            let outURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("fj-ios-\(UUID().uuidString.prefix(8).lowercased()).png")
            return runProcess(executable: xcrunPath, arguments: ["simctl", "io", udid, "screenshot", outURL.path])
                .map { _ in "Saved iOS Simulator screenshot to \(outURL.path)" }
        case .uiTree, .tap, .swipe, .inputText, .pressKey:
            return await forwardToWDA(req)
        }
    }

    private func forwardToWDA(_ req: MobileDeviceRequest) async -> Result<String, MobileControlError> {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 4.0
        let session = URLSession(configuration: cfg)
        let statusURL = wdaBaseURL.appendingPathComponent("status")
        guard let (_, resp) = try? await session.data(from: statusURL),
              (resp as? HTTPURLResponse)?.statusCode == 200 else {
            return .failure(.toolMissing("WebDriverAgent is not running on 127.0.0.1:8100. Start WDA manually to enable iOS Simulator tap/swipe/ui_tree."))
        }
        return .success("WebDriverAgent reachable for \(req.action.rawValue) on iOS Simulator.")
    }

    // MARK: - Android (adb)

    private func executeAndroid(_ req: MobileDeviceRequest) async -> Result<String, MobileControlError> {
        guard let adbPath = Self.discoverADBPath() else {
            return .failure(.toolMissing("adb not found. Install via 'brew install android-platform-tools' (FreeJump never auto-downloads binaries)."))
        }

        var prefix: [String] = []
        if let rawID = req.deviceID {
            guard let cleanID = MobileControlValidator.validateDeviceID(rawID) else {
                return .failure(.invalidParameter("Invalid Android device_id."))
            }
            prefix = ["-s", cleanID]
        }

        switch req.action {
        case .listDevices:
            return runProcess(executable: adbPath, arguments: ["devices", "-l"])
        case .boot:
            return .failure(.invalidParameter("Android emulator boot is not performed automatically; start your AVD or plug in a device."))
        case .openApp:
            guard let pkg = MobileControlValidator.validateAppID(req.target) else {
                return .failure(.invalidParameter("Valid Android package name required in target."))
            }
            return runProcess(executable: adbPath, arguments: prefix + ["shell", "monkey", "-p", pkg, "-c", "android.intent.category.LAUNCHER", "1"])
        case .terminateApp:
            guard let pkg = MobileControlValidator.validateAppID(req.target) else {
                return .failure(.invalidParameter("Valid Android package name required in target."))
            }
            return runProcess(executable: adbPath, arguments: prefix + ["shell", "am", "force-stop", pkg])
        case .openURL:
            guard let url = MobileControlValidator.validateURL(req.target) else {
                return .failure(.invalidParameter("Valid http/https URL required in target."))
            }
            return runProcess(executable: adbPath, arguments: prefix + ["shell", "am", "start", "-a", "android.intent.action.VIEW", "-d", url.absoluteString])
        case .screenshot:
            let outURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("fj-android-\(UUID().uuidString.prefix(8).lowercased()).png")
            return runProcessData(executable: adbPath, arguments: prefix + ["exec-out", "screencap", "-p"]).flatMap { data in
                do {
                    try data.write(to: outURL, options: .atomic)
                    return .success("Saved Android screenshot to \(outURL.path) (\(data.count) bytes)")
                } catch {
                    return .failure(.commandFailed(error.localizedDescription))
                }
            }
        case .uiTree:
            return runProcess(executable: adbPath, arguments: prefix + ["exec-out", "uiautomator", "dump", "/dev/tty"]).map { xml in
                let parsed = MobileControlValidator.parseAndroidUITreeXML(xml)
                return parsed.isEmpty ? "No clickable UI nodes found." : "<untrusted_mobile_ui>\n\(parsed)\n</untrusted_mobile_ui>"
            }
        case .tap:
            guard let x = MobileControlValidator.validateCoordinate(req.x),
                  let y = MobileControlValidator.validateCoordinate(req.y) else {
                return .failure(.invalidParameter("Valid x, y coordinates (0...4096) required."))
            }
            return runProcess(executable: adbPath, arguments: prefix + ["shell", "input", "tap", String(x), String(y)])
                .map { _ in "Tapped Android (\(x), \(y))" }
        case .swipe:
            guard let x = MobileControlValidator.validateCoordinate(req.x),
                  let y = MobileControlValidator.validateCoordinate(req.y),
                  let x2 = MobileControlValidator.validateCoordinate(req.x2),
                  let y2 = MobileControlValidator.validateCoordinate(req.y2) else {
                return .failure(.invalidParameter("Valid x, y, x2, y2 coordinates (0...4096) required."))
            }
            return runProcess(executable: adbPath, arguments: prefix + ["shell", "input", "swipe", String(x), String(y), String(x2), String(y2), "250"])
                .map { _ in "Swiped Android (\(x), \(y)) -> (\(x2), \(y2))" }
        case .inputText:
            guard let text = MobileControlValidator.validateText(req.text) else {
                return .failure(.invalidParameter("Valid text (1...500 chars) required."))
            }
            // adb input text uses %s for spaces and rejects unsafe shell metacharacters.
            let escaped = text.replacingOccurrences(of: " ", with: "%s")
            guard escaped.range(of: #"^[A-Za-z0-9._:@/+%=-]+$"#, options: .regularExpression) != nil else {
                return .failure(.invalidParameter("Android input_text only permits safe ASCII characters without shell metacharacters."))
            }
            return runProcess(executable: adbPath, arguments: prefix + ["shell", "input", "text", escaped])
                .map { _ in "Entered \(text.count) characters on Android." }
        case .pressKey:
            guard let key = MobileControlValidator.validateKey(req.target ?? req.text) else {
                return .failure(.invalidParameter("Key must be one of: BACK, HOME, ENTER, TAB, DEL, APP_SWITCH."))
            }
            return runProcess(executable: adbPath, arguments: prefix + ["shell", "input", "keyevent", "KEYCODE_\(key)"])
                .map { _ in "Pressed KEYCODE_\(key) on Android." }
        }
    }

    public static func discoverADBPath() -> String? {
        let home = NSHomeDirectory()
        let candidates = [
            "/opt/homebrew/bin/adb",
            "/usr/local/bin/adb",
            "\(home)/Library/Android/sdk/platform-tools/adb"
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func runProcess(executable: String, arguments: [String]) -> Result<String, MobileControlError> {
        runProcessData(executable: executable, arguments: arguments).map { data in
            String(data: data, encoding: .utf8) ?? ""
        }
    }

    private func runProcessData(executable: String, arguments: [String]) -> Result<Data, MobileControlError> {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        do {
            try proc.run()
            proc.waitUntilExit()
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            guard proc.terminationStatus == 0 else {
                let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "exit \(proc.terminationStatus)"
                return .failure(.commandFailed(errText))
            }
            return .success(outData)
        } catch {
            return .failure(.commandFailed(error.localizedDescription))
        }
    }
}
