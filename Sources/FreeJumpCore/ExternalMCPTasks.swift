import Foundation

/// Task lifecycle tools are advertised and routed only by the opt-in external bridge.
public enum ExternalMCPTaskCall: Equatable, Sendable {
    public static let startName = "start_window_task"
    public static let statusName = "window_task_status"
    public static let cancelName = "cancel_window_task"

    public enum Mode: String, Sendable {
        case readOnly = "read_only"
        case ask
    }

    case start(windowRef: String, prompt: String, mode: Mode)
    case status(UUID)
    case cancel(UUID)

    public static func recognizes(_ name: String) -> Bool {
        [startName, statusName, cancelName].contains(name)
    }

    public static func parse(_ name: String, arguments: [String: Any]) throws -> Self {
        if name == startName {
            guard Set(arguments.keys).isSubset(of: ["window_ref", "prompt", "mode"]),
                  let windowRef = arguments["window_ref"] as? String,
                  let prompt = arguments["prompt"] as? String,
                  !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  prompt.utf8.count <= 4096 else { throw MacToolContractError.invalidArguments }
            try MacToolContractValidator.validateRef(windowRef, prefix: "win_")
            let mode: Mode
            if let supplied = arguments["mode"] {
                guard let value = supplied as? String, let parsed = Mode(rawValue: value) else {
                    throw MacToolContractError.invalidArguments
                }
                mode = parsed
            } else {
                mode = .readOnly
            }
            return .start(windowRef: windowRef, prompt: prompt, mode: mode)
        }
        guard Set(arguments.keys) == ["task_id"], let raw = arguments["task_id"] as? String,
              let id = UUID(uuidString: raw) else { throw MacToolContractError.invalidArguments }
        switch name {
        case statusName: return .status(id)
        case cancelName: return .cancel(id)
        default: throw MacToolContractError.invalidArguments
        }
    }

    public static func toolDefinitions() -> [[String: Any]] {
        let id = ["task_id": ["type": "string", "format": "uuid"]]
        return [
            definition(startName, "Start a task on a scoped window. Default is read_only. In ask mode, each AX write requires native approval.", [
                "window_ref": ["type": "string"], "prompt": ["type": "string", "maxLength": 4096],
                "mode": ["type": "string", "enum": ["read_only", "ask"]]
            ], required: ["window_ref", "prompt"]),
            definition(statusName, "Check status or retrieve the result of a window task.", id),
            definition(cancelName, "Cancel an active window task by ID.", id)
        ]
    }

    private static func definition(
        _ name: String, _ description: String, _ fields: [String: [String: Any]], required: [String]? = nil
    ) -> [String: Any] {
        [
            "name": name,
            "description": description,
            "inputSchema": [
                "type": "object", "properties": fields, "required": required ?? fields.keys.sorted(), "additionalProperties": false
            ]
        ]
    }
}

/// Owns one external task at a time and keeps a bounded, in-memory result history.
public actor ExternalMCPTasks {
    public enum Outcome: Equatable, Sendable {
        case running, cancelling, completed(String), needsInput(String), failed(String), cancelled

        public var fields: [String: String] {
            switch self {
            case .running: return ["status": "running"]
            case .cancelling: return ["status": "cancelling"]
            case .completed(let text): return ["status": "completed", "result": text]
            case .needsInput(let text): return ["status": "needs_input", "result": text]
            case .failed(let text): return ["status": "failed", "message": text]
            case .cancelled: return ["status": "cancelled"]
            }
        }
    }

    private var current: (id: UUID, task: Task<Void, Never>)?
    private var outcomes: [UUID: Outcome] = [:]
    private var order: [UUID] = []

    public init() {}

    public func start(id: UUID, operation: @escaping @Sendable () async -> Outcome) -> Bool {
        guard current == nil else { return false }
        order.append(id)
        outcomes[id] = .running
        if order.count > 12 { outcomes.removeValue(forKey: order.removeFirst()) }
        let task = Task {
            let result = await operation()
            outcomes[id] = Task.isCancelled ? .cancelled : result
            current = nil
        }
        current = (id, task)
        return true
    }

    public func status(_ id: UUID) -> Outcome? { outcomes[id] }

    public func cancel(_ id: UUID) -> Outcome? {
        if current?.id == id {
            outcomes[id] = .cancelling
            current?.task.cancel()
        }
        return outcomes[id]
    }

    public func cancelRunning() {
        if let id = current?.id { _ = cancel(id) }
    }
}
