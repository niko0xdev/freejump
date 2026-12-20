import Foundation
import Darwin

/// Builds safe, deterministic child environments and manages isolated temp directories
/// and POSIX process groups so Stop terminates the entire tree (CLI + tool subprocesses).
public enum ChildEnvironmentBuilder {
    public static func buildPATH(
        executablePath: String,
        extraDirectories: [String] = [],
        homeDirectory: String = NSHomeDirectory()
    ) -> String {
        var dirs: [String] = []
        let exeDir = URL(fileURLWithPath: executablePath).deletingLastPathComponent().path
        if !exeDir.isEmpty { dirs.append(exeDir) }
        dirs.append(contentsOf: extraDirectories)
        let standard = [
            "/opt/homebrew/bin",
            "\(homeDirectory)/.bun/bin",
            "\(homeDirectory)/.local/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin"
        ]
        dirs.append(contentsOf: standard)
        var seen = Set<String>()
        var unique: [String] = []
        for dir in dirs where !dir.isEmpty && !seen.contains(dir) {
            seen.insert(dir)
            unique.append(dir)
        }
        return unique.joined(separator: ":")
    }
}

public final class IsolatedTempDirectory: @unchecked Sendable {
    public let url: URL
    private let lock = NSLock()
    private var removed = false

    public init(prefix: String = "freejump-session") throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        self.url = dir
    }

    public func cleanup() {
        lock.lock()
        guard !removed else {
            lock.unlock()
            return
        }
        removed = true
        lock.unlock()
        try? FileManager.default.removeItem(at: url)
    }

    deinit {
        cleanup()
    }
}

public enum ProcessGroupError: Error, Equatable, Sendable {
    case launchFailed(Int32)
    case pipeFailed
    case writeFailed
    case outputLimitExceeded
    case timedOut
    case cancelled
}

public final class OwnedProcessGroup: @unchecked Sendable {
    public let pid: pid_t
    public let stdinFD: Int32
    public let stdoutFD: Int32
    public let stderrFD: Int32

    private let lock = NSLock()
    private var reaped = false
    private var exitStatus: Int32 = -1
    private var stdinClosed = false
    private var stdoutClosed = false
    private var stderrClosed = false
    private var terminated = false

    private init(pid: pid_t, stdinFD: Int32, stdoutFD: Int32, stderrFD: Int32) {
        self.pid = pid
        self.stdinFD = stdinFD
        self.stdoutFD = stdoutFD
        self.stderrFD = stderrFD
    }

    public static func spawn(
        executablePath: String,
        arguments: [String],
        currentDirectory: URL,
        environment: [String: String],
        captureStderr: Bool = true
    ) throws -> OwnedProcessGroup {
        guard executablePath.hasPrefix("/"),
              FileManager.default.isExecutableFile(atPath: executablePath) else {
            throw ProcessGroupError.launchFailed(ENOENT)
        }

        var inPipe: [Int32] = [-1, -1]
        var outPipe: [Int32] = [-1, -1]
        var errPipe: [Int32] = [-1, -1]

        guard pipe(&inPipe) == 0 else { throw ProcessGroupError.pipeFailed }
        guard pipe(&outPipe) == 0 else {
            close(inPipe[0]); close(inPipe[1])
            throw ProcessGroupError.pipeFailed
        }
        if captureStderr {
            guard pipe(&errPipe) == 0 else {
                close(inPipe[0]); close(inPipe[1])
                close(outPipe[0]); close(outPipe[1])
                throw ProcessGroupError.pipeFailed
            }
        }

        _ = fcntl(inPipe[1], F_SETNOSIGPIPE, 1)
        _ = fcntl(inPipe[0], F_SETFD, FD_CLOEXEC)
        _ = fcntl(inPipe[1], F_SETFD, FD_CLOEXEC)
        _ = fcntl(outPipe[0], F_SETFD, FD_CLOEXEC)
        _ = fcntl(outPipe[1], F_SETFD, FD_CLOEXEC)
        if captureStderr {
            _ = fcntl(errPipe[0], F_SETFD, FD_CLOEXEC)
            _ = fcntl(errPipe[1], F_SETFD, FD_CLOEXEC)
        }

        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        posix_spawn_file_actions_adddup2(&fileActions, inPipe[0], STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, outPipe[1], STDOUT_FILENO)
        if captureStderr {
            posix_spawn_file_actions_adddup2(&fileActions, errPipe[1], STDERR_FILENO)
        } else {
            posix_spawn_file_actions_addopen(&fileActions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        }
        posix_spawn_file_actions_addchdir_np(&fileActions, currentDirectory.path)

        var attrs: posix_spawnattr_t?
        posix_spawnattr_init(&attrs)
        defer { posix_spawnattr_destroy(&attrs) }
        // Place the child in its own process group (pgid == child pid).
        posix_spawnattr_setflags(&attrs, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&attrs, 0)

        let argvStrings = [executablePath] + arguments
        var argv: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) }
        argv.append(nil)
        defer { argv.forEach { if let p = $0 { free(p) } } }

        let envStrings = environment.map { "\($0.key)=\($0.value)" }
        var envp: [UnsafeMutablePointer<CChar>?] = envStrings.map { strdup($0) }
        envp.append(nil)
        defer { envp.forEach { if let p = $0 { free(p) } } }

        var childPID: pid_t = 0
        let rc = posix_spawn(&childPID, executablePath, &fileActions, &attrs, &argv, &envp)

        close(inPipe[0])
        close(outPipe[1])
        if captureStderr { close(errPipe[1]) }

        guard rc == 0 else {
            close(inPipe[1])
            close(outPipe[0])
            if captureStderr { close(errPipe[0]) }
            throw ProcessGroupError.launchFailed(rc)
        }

        return OwnedProcessGroup(
            pid: childPID,
            stdinFD: inPipe[1],
            stdoutFD: outPipe[0],
            stderrFD: captureStderr ? errPipe[0] : -1
        )
    }

    public func isRunning() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if reaped { return false }
        var status: Int32 = 0
        let result = waitpid(pid, &status, WNOHANG)
        if result == pid {
            reaped = true
            exitStatus = status
            return false
        }
        return result == 0
    }

    public func writeAll(_ data: Data) throws {
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(stdinFD, base.advanced(by: offset), raw.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw ProcessGroupError.writeFailed
                }
                if n == 0 { throw ProcessGroupError.writeFailed }
                offset += n
            }
        }
    }

    public func closeStdin() {
        lock.lock()
        defer { lock.unlock() }
        guard !stdinClosed else { return }
        stdinClosed = true
        close(stdinFD)
    }

    public func closeStdout() {
        lock.lock()
        defer { lock.unlock() }
        guard !stdoutClosed else { return }
        stdoutClosed = true
        close(stdoutFD)
    }

    public func closeStderr() {
        lock.lock()
        defer { lock.unlock() }
        guard !stderrClosed, stderrFD >= 0 else { return }
        stderrClosed = true
        close(stderrFD)
    }

    /// Terminates the entire owned process group: SIGTERM, grace period, then SIGKILL.
    public func terminateGroup(graceMilliseconds: Int = 400) {
        lock.lock()
        if terminated {
            lock.unlock()
            return
        }
        terminated = true
        let alreadyReaped = reaped
        lock.unlock()

        if !alreadyReaped {
            // Send SIGTERM to the process group (-pid).
            _ = kill(-pid, SIGTERM)
        }

        let deadline = Date().addingTimeInterval(Double(graceMilliseconds) / 1000.0)
        while Date() < deadline {
            if !isRunning() {
                // Still send SIGKILL to the group in case a grandchild escaped exit timing.
                _ = kill(-pid, SIGKILL)
                return
            }
            usleep(20_000)
        }
        _ = kill(-pid, SIGKILL)
        _ = waitForExit()
    }

    @discardableResult
    public func waitForExit() -> Int32 {
        lock.lock()
        if reaped {
            let status = exitStatus
            lock.unlock()
            return status
        }
        lock.unlock()

        var status: Int32 = 0
        while true {
            let rc = waitpid(pid, &status, 0)
            if rc == pid {
                lock.lock()
                reaped = true
                exitStatus = status
                lock.unlock()
                return status
            }
            if rc < 0 && errno == EINTR { continue }
            lock.lock()
            reaped = true
            lock.unlock()
            return -1
        }
    }

    public func normalizedExitCode(rawStatus: Int32) -> Int32 {
        // WIFEXITED / WEXITSTATUS equivalent in Darwin.
        if (rawStatus & 0x7f) == 0 {
            return (rawStatus >> 8) & 0xff
        }
        return -((rawStatus & 0x7f))
    }

    public static func groupHasLivingProcesses(pgid: pid_t) -> Bool {
        // kill(-pgid, 0) returns 0 if any process exists in the group, or -1 with EPERM.
        let rc = kill(-pgid, 0)
        return rc == 0 || errno == EPERM
    }

    deinit {
        closeStdin()
        closeStdout()
        closeStderr()
        if isRunning() {
            terminateGroup(graceMilliseconds: 100)
        }
    }
}
