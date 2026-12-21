import Foundation

/// Discovers installed agent CLIs from absolute search directories, runs `--version`
/// probes without invoking any model, and exposes capability metadata.
public actor AgentRegistry {
    public typealias VersionRunner = @Sendable (String, [String]) -> (exitCode: Int32, output: String)

    private let searchDirectories: [String]
    private let explicitOverrides: [AgentKind: String]
    private let versionRunner: VersionRunner
    private var cached: [AgentKind: AgentDescriptor] = [:]

    public static func defaultSearchDirectories(homeDirectory: String = NSHomeDirectory()) -> [String] {
        var dirs = [
            "/opt/homebrew/bin",
            "\(homeDirectory)/.bun/bin",
            "\(homeDirectory)/.local/bin",
            "\(homeDirectory)/.volta/bin",
            "\(homeDirectory)/.npm-global/bin",
            "\(homeDirectory)/Library/pnpm"
        ]
        let nvmDir = "\(homeDirectory)/.nvm/versions/node"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvmDir) {
            let sorted = versions.sorted { a, b in
                a.compare(b, options: .numeric) == .orderedDescending
            }
            for ver in sorted {
                dirs.append("\(nvmDir)/\(ver)/bin")
            }
        }
        dirs.append(contentsOf: ["/usr/local/bin", "/usr/bin", "/bin"])
        return dirs
    }

    public init(
        searchDirectories: [String]? = nil,
        explicitOverrides: [AgentKind: String] = [:],
        versionRunner: VersionRunner? = nil
    ) {
        self.searchDirectories = searchDirectories ?? Self.defaultSearchDirectories()
        self.explicitOverrides = explicitOverrides
        self.versionRunner = versionRunner ?? Self.defaultVersionRunner
    }

    public func discoverAll() -> [AgentDescriptor] {
        AgentKind.allCases.map { discover($0) }
    }

    public func discover(_ kind: AgentKind) -> AgentDescriptor {
        guard let executablePath = findExecutable(for: kind) else {
            let descriptor = AgentDescriptor(
                kind: kind,
                executablePath: nil,
                version: nil,
                supportedVersionRange: kind.supportedVersionRange,
                status: .missing,
                capabilities: kind.defaultCapabilities,
                remediationHint: Self.missingHint(for: kind)
            )
            cached[kind] = descriptor
            return descriptor
        }

        let probe = versionRunner(executablePath, ["--version"])
        guard probe.exitCode == 0 else {
            let descriptor = AgentDescriptor(
                kind: kind,
                executablePath: executablePath,
                version: nil,
                supportedVersionRange: kind.supportedVersionRange,
                status: .probeFailed,
                capabilities: kind.defaultCapabilities,
                remediationHint: "\(kind.displayName) was found at \(executablePath), but '--version' exited with code \(probe.exitCode). Reinstall or check execute permissions."
            )
            cached[kind] = descriptor
            return descriptor
        }

        let parsedVersion = Self.extractVersion(from: probe.output)
        let status: AgentProbeStatus
        let hint: String?
        if let parsedVersion, !Self.isSupportedVersion(parsedVersion, for: kind) {
            status = .unsupportedVersion
            hint = "Upgrade \(kind.displayName) to \(kind.supportedVersionRange) (detected \(parsedVersion))."
        } else {
            status = .available
            hint = nil
        }

        let descriptor = AgentDescriptor(
            kind: kind,
            executablePath: executablePath,
            version: parsedVersion ?? probe.output.trimmingCharacters(in: .whitespacesAndNewlines),
            supportedVersionRange: kind.supportedVersionRange,
            status: status,
            capabilities: kind.defaultCapabilities,
            remediationHint: hint
        )
        cached[kind] = descriptor
        return descriptor
    }

    public func descriptor(for kind: AgentKind) -> AgentDescriptor? {
        cached[kind]
    }

    private func findExecutable(for kind: AgentKind) -> String? {
        if let override = explicitOverrides[kind],
           override.hasPrefix("/"),
           FileManager.default.isExecutableFile(atPath: override) {
            return override
        }
        let name = kind.defaultExecutableName
        for dir in searchDirectories where dir.hasPrefix("/") {
            let candidate = URL(fileURLWithPath: dir).appendingPathComponent(name).path
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    public static func extractVersion(from output: String) -> String? {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let regex = try? NSRegularExpression(pattern: #"(?<![0-9])(\d+\.\d+(?:\.\d+)?)(?![0-9])"#) else {
            return trimmed
        }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        guard let match = regex.firstMatch(in: trimmed, range: range),
              let versionRange = Range(match.range(at: 1), in: trimmed) else {
            return nil
        }
        return String(trimmed[versionRange])
    }

    public static func isSupportedVersion(_ version: String, for kind: AgentKind) -> Bool {
        let parts = version.split(separator: ".").compactMap { Int($0) }
        guard parts.count >= 2 else { return true }
        let major = parts[0]
        let minor = parts[1]
        switch kind {
        case .claudeCode: return major >= 2
        case .codex: return major > 0 || minor >= 100
        case .openCode: return major >= 1
        case .pi: return major > 0 || minor >= 1
        case .geminiCLI: return major > 0 || minor >= 1
        }
    }

    private static func missingHint(for kind: AgentKind) -> String {
        switch kind {
        case .claudeCode:
            return "Install Claude Code (`claude`) and ensure it is in /opt/homebrew/bin, /usr/local/bin, or ~/.local/bin."
        case .codex:
            return "Install Codex CLI (`codex`) and ensure it is in /opt/homebrew/bin, /usr/local/bin, or ~/.local/bin."
        case .openCode:
            return "Install OpenCode (`opencode`) via Bun or Homebrew and ensure it is in ~/.bun/bin or /opt/homebrew/bin."
        case .pi:
            return "Install Pi coding agent (`pi`) if you want to use it; it is optional and does not support MCP Mac control."
        case .geminiCLI:
            return "Install Gemini CLI (`gemini`) via npm or Homebrew (`npm i -g @google/gemini-cli`)."
        }
    }

    private static let defaultVersionRunner: VersionRunner = { executablePath, arguments in
        guard let dir = try? IsolatedTempDirectory(prefix: "freejump-probe") else {
            return (-1, "")
        }
        defer { dir.cleanup() }
        let env = [
            "HOME": dir.url.path,
            "PATH": ChildEnvironmentBuilder.buildPATH(executablePath: executablePath)
        ]
        guard let proc = try? OwnedProcessGroup.spawn(
            executablePath: executablePath,
            arguments: arguments,
            currentDirectory: dir.url,
            environment: env,
            captureStderr: true
        ) else {
            return (-1, "")
        }
        proc.closeStdin()

        var out = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(5.0)
        while Date() < deadline && out.count < 8192 {
            var pfd = pollfd(fd: proc.stdoutFD, events: Int16(POLLIN), revents: 0)
            let pr = poll(&pfd, 1, 100)
            if pr > 0 {
                let n = buf.withUnsafeMutableBytes { Darwin.read(proc.stdoutFD, $0.baseAddress, $0.count) }
                if n > 0 {
                    out.append(contentsOf: buf.prefix(n))
                } else {
                    break
                }
            } else if pr == 0 && !proc.isRunning() {
                break
            } else if pr < 0 && errno != EINTR {
                break
            }
        }
        let exitDeadline = min(deadline, Date().addingTimeInterval(0.5))
        while proc.isRunning() && Date() < exitDeadline {
            usleep(10_000)
        }
        let timedOut = proc.isRunning()
        if timedOut {
            proc.terminateGroup(graceMilliseconds: 150)
        }
        let raw = proc.waitForExit()
        proc.closeStdout()
        proc.closeStderr()
        let code = timedOut ? -1 : proc.normalizedExitCode(rawStatus: raw)
        return (code, String(decoding: out, as: UTF8.self))
    }
}
