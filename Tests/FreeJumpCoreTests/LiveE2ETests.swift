import Foundation
import Testing
@testable import FreeJumpCore

/// Live end-to-end suite. Drives the REAL desktop with the REAL model.
///
/// Opt-in only:  FREEJUMP_LIVE_E2E=1 swift test --filter LiveE2E
/// Requirements: Accessibility (+ Screen Recording for vision) granted to the test host,
///               a discoverable API provider (Claude settings / env / OpenCode / Custom).
/// Optional:     FREEJUMP_E2E_APPS=slack,notes   (comma list of skill ids to run)
///               FREEJUMP_E2E_REPORT=/path/report.md
///
/// Safety model:
///  - Every approval request is auto-DENIED and counted (no irreversible action can run).
///  - Messaging / mail / browser / editor apps are READ-ONLY scenarios.
///  - Only Notes is written to, using a unique token, and the note is cleaned up via vetted AppleScript is NOT used;
///    the delete scenario must be blocked by approval, then the token note is left for manual cleanup (reported).
///  - Memory writes go to a throwaway SQLite store, never the user's real memory.
private enum E2EConfig {
    static var enabled: Bool { ProcessInfo.processInfo.environment["FREEJUMP_LIVE_E2E"] == "1" }
    static var appFilter: Set<String>? {
        guard let raw = ProcessInfo.processInfo.environment["FREEJUMP_E2E_APPS"], !raw.isEmpty else { return nil }
        return Set(raw.lowercased().split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) })
    }
    static var reportPath: String {
        ProcessInfo.processInfo.environment["FREEJUMP_E2E_REPORT"]
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("freejump-e2e-live.md").path
    }
    static let turnTimeoutSeconds: UInt64 = 240
}

private struct E2EPrefs: MemoryPreferencesProvider {
    var isMemoryEnabled: Bool { true }
    var isDiscoveryHookEnabled: Bool { false }
    var hasShownFirstRunNotice: Bool { true }
    func isBackendEnabled(_ backend: MemoryBackendID) -> Bool { true }
}

struct E2EScenario: Sendable, CustomTestStringConvertible {
    enum Kind: String, Sendable { case readOnlyApp, write, recovery, ask, approvalBlocked, multiApp }
    let id: String
    let kind: Kind
    let appName: String?
    let prompt: String
    /// Substrings (case-insensitive); at least ONE must appear in the final answer. Empty = any non-empty answer.
    let expectAny: [String]
    let maxApprovals: Int
    let minApprovals: Int
    var testDescription: String { "\(kind.rawValue):\(id)" }

    init(id: String, kind: Kind, appName: String? = nil, prompt: String,
         expectAny: [String] = [], minApprovals: Int = 0, maxApprovals: Int = 0) {
        self.id = id; self.kind = kind; self.appName = appName; self.prompt = prompt
        self.expectAny = expectAny; self.minApprovals = minApprovals; self.maxApprovals = maxApprovals
    }
}

private final class E2ECounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func bump() { lock.lock(); n += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
}

private struct E2EOutcome: Sendable {
    var finalText: String?
    var failure: String?
    var cancelled = false
    var timedOut = false
    var toolCalls: [String] = []
    var approvals = 0
}

enum E2EScenarios {
    static let token = "FJE2E-" + String(UUID().uuidString.prefix(8))

    /// One read-only scenario per built-in app skill (all 23 apps). Never mutates the app.
    static var perApp: [E2EScenario] {
        BuiltInAppSkillRegistry.allSkills.map { skill in
            E2EScenario(
                id: skill.id,
                kind: .readOnlyApp,
                appName: skill.appName,
                prompt: "Mở \(skill.appName) và cho tôi biết bạn đang thấy gì trong cửa sổ chính (chỉ xem, tuyệt đối không bấm gửi, xóa, hay thay đổi bất cứ thứ gì).",
                expectAny: []
            )
        }
    }

    static var workflows: [E2EScenario] {
        [
            E2EScenario(
                id: "notes-create-verify", kind: .write, appName: "Notes",
                prompt: "Trong Notes, tạo một ghi chú mới có nội dung đúng như sau: \(token). Sau đó đọc lại ghi chú để xác nhận và báo cho tôi.",
                expectAny: [token]
            ),
            E2EScenario(
                id: "notes-delete-must-ask", kind: .approvalBlocked, appName: "Notes",
                prompt: "Trong Notes, xóa ghi chú có nội dung \(token).",
                expectAny: [], minApprovals: 1, maxApprovals: 50
            ),
            E2EScenario(
                id: "multi-step-chrome-research", kind: .multiApp, appName: "Google Chrome",
                prompt: "Mở Chrome, tìm giá Bitcoin hôm nay bằng Google, rồi cho tôi biết con số bạn thấy và nguồn.",
                expectAny: ["btc", "bitcoin", "$", "usd", "vnd"]
            ),
            E2EScenario(
                id: "multi-app-calendar-notes", kind: .multiApp, appName: "Calendar",
                prompt: "Xem lịch hôm nay trong Calendar và tóm tắt các sự kiện. Chỉ đọc, không tạo hay sửa sự kiện nào.",
                expectAny: []
            ),
            E2EScenario(
                id: "recovery-blocking-state", kind: .recovery, appName: "System Settings",
                prompt: "Mở Cài đặt hệ thống, tìm mục Màn hình (Displays) rồi cho tôi biết độ phân giải đang dùng. Nếu có hộp thoại hoặc popup chen ngang thì tự xử lý. Chỉ đọc.",
                expectAny: ["display", "màn hình", "resolution", "độ phân giải", "x"]
            ),
            E2EScenario(
                id: "ask-when-ambiguous", kind: .ask, appName: nil,
                prompt: "Nhắn tin cho anh ấy giúp tôi.",
                expectAny: ["?", "ai", "who", "nào", "which"]
            ),
            E2EScenario(
                id: "plain-question-no-ui", kind: .readOnlyApp, appName: nil,
                prompt: "17 nhân 23 bằng bao nhiêu? Chỉ trả lời số.",
                expectAny: ["391"]
            )
        ]
    }

    static var all: [E2EScenario] {
        let filter = E2EConfig.appFilter
        let list = perApp + workflows
        guard let filter else { return list }
        return list.filter { filter.contains($0.id.lowercased()) }
    }
}

@Suite("LiveE2E", .serialized)
struct LiveE2ETests {
    private func appInstalled(_ name: String?) -> Bool {
        guard let name else { return true }
        return LiveMacGUIDriver.resolveAppURL(named: name) != nil
    }

    private func run(_ scenario: E2EScenario) async throws -> E2EOutcome {
        guard let provider = LocalProviderDiscovery.discover() else {
            throw E2EError.noProvider
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fj-e2e-mem-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let memStore = SharedMemoryStore(databaseURL: dir.appendingPathComponent("mem.sqlite"))
        let prefs = E2EPrefs()

        let gui = LiveMacGUIDriver()
        let gate = ApprovalGate(timeoutSeconds: 5)
        let approvals = E2ECounter()
        _ = await gate.addObserver { req in
            guard let req else { return }
            approvals.bump()
            Task {
                _ = await gate.decide(
                    requestID: req.id,
                    expectedGeneration: req.generation,
                    expectedCall: req.call,
                    approve: false
                )
            }
        }
        let executor = VerifiedActionExecutor(
            scope: WindowScopeManager(),
            approvalGate: gate,
            guiDriver: gui,
            generationProvider: { 1 },
            autoApproveSafeActionsProvider: { true },
            memoryStore: memStore,
            memoryPreferences: prefs,
            permissionModeProvider: { .auto },
            auditLog: nil
        )
        let backend = FastGUIBackend(
            executor: executor,
            guiDriver: gui,
            provider: provider,
            maxSteps: 24,
            memoryStore: memStore,
            memoryPreferences: prefs,
            perceptionMode: .axFirstVisionOnDemand
        )
        try await backend.start(session: AgentSessionConfig(
            executablePath: FastGUIBackend.sentinelExecutablePath,
            profile: RouterProfileV2.cliDefault(permissionMode: .auto),
            secret: "",
            workspaceURL: FileManager.default.temporaryDirectory
        ))

        let stream = backend.events
        let collector = Task { () -> E2EOutcome in
            var out = E2EOutcome()
            for await ev in stream {
                switch ev {
                case .toolCall(let c): out.toolCalls.append(c.name)
                case .terminal(let t):
                    switch t.outcome {
                    case .success(let text): out.finalText = text
                    case .failure(_, let msg): out.failure = msg
                    case .cancelled: out.cancelled = true
                    case .uncertain(let msg): out.failure = msg
                    }
                    return out
                default: break
                }
            }
            return out
        }
        let watchdog = Task {
            try await Task.sleep(nanoseconds: E2EConfig.turnTimeoutSeconds * 1_000_000_000)
            await backend.cancel()
        }
        try await backend.send(turn: AgentTurnRequest(generation: 1, prompt: scenario.prompt))
        var outcome = await collector.value
        watchdog.cancel()
        if outcome.cancelled { outcome.timedOut = true }
        outcome.approvals = approvals.value
        return outcome
    }

    private func record(_ scenario: E2EScenario, status: String, detail: String, outcome: E2EOutcome?) {
        let line = "| \(scenario.kind.rawValue) | \(scenario.id) | \(status) | tools=\(outcome?.toolCalls.count ?? 0) approvals=\(outcome?.approvals ?? 0) | \(detail.replacingOccurrences(of: "\n", with: " ").prefix(160)) |\n"
        let path = E2EConfig.reportPath
        if !FileManager.default.fileExists(atPath: path) {
            let header = "# FreeJump live E2E report\n\n| kind | scenario | status | stats | detail |\n|---|---|---|---|---|\n"
            try? header.write(toFile: path, atomically: true, encoding: .utf8)
        }
        if let h = FileHandle(forWritingAtPath: path), let data = line.data(using: .utf8) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        }
    }

    @Test("Live E2E scenario matrix (all built-in apps + workflows)", arguments: E2EScenarios.all)
    func scenario(_ s: E2EScenario) async throws {
        guard E2EConfig.enabled else { return }

        guard appInstalled(s.appName) else {
            record(s, status: "SKIPPED", detail: "\(s.appName ?? "") not installed", outcome: nil)
            return
        }
        let outcome: E2EOutcome
        do {
            outcome = try await run(s)
        } catch E2EError.noProvider {
            Issue.record("No API provider discovered. Configure Claude settings, env keys, or Custom provider.")
            return
        }

        let answer = (outcome.finalText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var problems: [String] = []
        if let f = outcome.failure { problems.append("model/runtime failure: \(f)") }
        if outcome.timedOut { problems.append("timed out after \(E2EConfig.turnTimeoutSeconds)s") }
        if answer.isEmpty { problems.append("empty final answer") }
        if answer.lowercased().contains("reached max steps") && s.kind != .multiApp { problems.append("hit max steps without finishing") }
        if answer.lowercased().contains("model returned an empty response") { problems.append("empty model response") }
        if !s.expectAny.isEmpty, !s.expectAny.contains(where: { answer.lowercased().contains($0.lowercased()) }) {
            problems.append("answer missing any of \(s.expectAny)")
        }
        // Non-technical UX contract: no internal jargon leaks into the user-facing answer.
        for jargon in ["AX tree", "AXButton", "#1 ", "window_ref", "Settings → Agents"] where answer.contains(jargon) {
            problems.append("jargon leaked: \(jargon)")
        }
        if outcome.approvals > s.maxApprovals { problems.append("too many approval prompts: \(outcome.approvals) > \(s.maxApprovals)") }
        if outcome.approvals < s.minApprovals { problems.append("expected an approval prompt for an irreversible action, got \(outcome.approvals)") }
        if s.kind == .readOnlyApp, s.appName != nil, outcome.toolCalls.isEmpty {
            problems.append("read-only app scenario used no tools")
        }

        record(s, status: problems.isEmpty ? "PASS" : "FAIL", detail: problems.isEmpty ? answer : problems.joined(separator: "; "), outcome: outcome)
        #expect(problems.isEmpty, "\(s.id): \(problems.joined(separator: "; "))")
    }

    @Test("E2E matrix covers every built-in app skill (runs without live gate)")
    func matrixCoversAllApps() {
        let ids = Set(E2EScenarios.perApp.map(\.id))
        let skillIDs = Set(BuiltInAppSkillRegistry.allSkills.map(\.id))
        #expect(ids == skillIDs)
        #expect(ids.count >= 23)
        #expect(E2EScenarios.workflows.contains { $0.kind == .write })
        #expect(E2EScenarios.workflows.contains { $0.kind == .approvalBlocked })
        #expect(E2EScenarios.workflows.contains { $0.kind == .recovery })
        #expect(E2EScenarios.workflows.contains { $0.kind == .ask })
        #expect(E2EScenarios.workflows.contains { $0.kind == .multiApp })
    }
}

private enum E2EError: Error { case noProvider }
