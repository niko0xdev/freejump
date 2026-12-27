import Darwin
import Foundation

public struct SavedChatMessage: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let role: String
    public let text: String
    public let timestamp: Date
    public let toolSummary: String?
    public let sourceBadge: String?

    public init(
        id: UUID = UUID(),
        role: String,
        text: String,
        timestamp: Date = Date(),
        toolSummary: String? = nil,
        sourceBadge: String? = nil
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.timestamp = timestamp
        self.toolSummary = toolSummary
        self.sourceBadge = sourceBadge
    }
}

public struct SavedHistoryPair: Codable, Equatable, Sendable {
    public let role: String
    public let text: String

    public init(role: String, text: String) {
        self.role = role
        self.text = text
    }
}

public struct SavedChatSession: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var title: String
    public let createdAt: Date
    public var updatedAt: Date
    public var messages: [SavedChatMessage]
    public var compactedHistory: [SavedHistoryPair]
    public var qualityMode: AgentQualityMode
    public var totalTokens: Int

    public init(
        id: UUID = UUID(),
        title: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        messages: [SavedChatMessage] = [],
        compactedHistory: [SavedHistoryPair] = [],
        qualityMode: AgentQualityMode = .fast,
        totalTokens: Int = 0
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.messages = messages
        self.compactedHistory = compactedHistory
        self.qualityMode = qualityMode
        self.totalTokens = totalTokens
    }
}

public struct ChatSessionSummary: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let title: String
    public let updatedAt: Date
    public let messageCount: Int
    public let qualityMode: AgentQualityMode

    public init(id: UUID, title: String, updatedAt: Date, messageCount: Int, qualityMode: AgentQualityMode) {
        self.id = id
        self.title = title
        self.updatedAt = updatedAt
        self.messageCount = messageCount
        self.qualityMode = qualityMode
    }
}

public final class ChatSessionPreferences: @unchecked Sendable {
    public static let shared = ChatSessionPreferences()
    public static let enabledKey = "io.github.niko0xdev.freejump.saved-chats.enabled"

    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var isEnabled: Bool {
        get {
            lock.lock(); defer { lock.unlock() }
            if defaults.object(forKey: Self.enabledKey) == nil { return true }
            return defaults.bool(forKey: Self.enabledKey)
        }
        set {
            lock.lock(); defer { lock.unlock() }
            defaults.set(newValue, forKey: Self.enabledKey)
        }
    }
}

/// Persists resumable chat sessions locally under `~/Library/Application Support/FreeJump/chats/` (`0600`).
/// Every save scrubs secrets via `SecretRedactor.redactPatterns` and `VaultValueRedactor.shared.redact`.
public actor ChatSessionStore {
    public static let shared = ChatSessionStore()
    public static let primaryPersonalSessionID = UUID(uuidString: "00000000-0000-0000-0000-00000000F001")!
    public static let exportSchemaVersion = 1

    private let directoryURL: URL

    public init(directoryURL: URL? = nil) {
        self.directoryURL = directoryURL ?? Self.defaultDirectoryURL()
    }

    public static func defaultDirectoryURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("FreeJump/chats")
    }

    private func fileURL(for id: UUID) -> URL {
        directoryURL.appendingPathComponent("\(id.uuidString.lowercased()).json")
    }

    private static func redact(_ raw: String) -> String {
        SecretRedactor.redactPatterns(VaultValueRedactor.shared.redact(raw))
    }

    @discardableResult
    public func save(_ session: SavedChatSession) throws -> SavedChatSession {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let redactedMessages = session.messages.map { msg in
            SavedChatMessage(
                id: msg.id,
                role: msg.role,
                text: Self.redact(msg.text),
                timestamp: msg.timestamp,
                toolSummary: msg.toolSummary.map(Self.redact),
                sourceBadge: msg.sourceBadge
            )
        }
        let redactedHistory = session.compactedHistory.map { pair in
            SavedHistoryPair(role: pair.role, text: Self.redact(pair.text))
        }
        let cleanTitle = ElementTextHygiene.clean(Self.redact(session.title), maxLength: 80)
        let sanitized = SavedChatSession(
            id: session.id,
            title: cleanTitle.isEmpty ? "Chat" : cleanTitle,
            createdAt: session.createdAt,
            updatedAt: Date(),
            messages: redactedMessages,
            compactedHistory: redactedHistory,
            qualityMode: session.qualityMode,
            totalTokens: session.totalTokens
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(sanitized)
        let url = fileURL(for: sanitized.id)
        try data.write(to: url, options: .atomic)
        _ = chmod(url.path, 0o600)
        return sanitized
    }

    public func load(id: UUID) -> SavedChatSession? {
        let url = fileURL(for: id)
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(SavedChatSession.self, from: data)
    }

    public func listSummaries(limit: Int = 50) -> [ChatSessionSummary] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil) else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let sessions: [SavedChatSession] = files
            .filter { $0.pathExtension == "json" }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? decoder.decode(SavedChatSession.self, from: data)
            }
            .sorted { $0.updatedAt > $1.updatedAt }
        return sessions.prefix(max(1, limit)).map {
            ChatSessionSummary(
                id: $0.id,
                title: $0.title,
                updatedAt: $0.updatedAt,
                messageCount: $0.messages.count,
                qualityMode: $0.qualityMode
            )
        }
    }

    public func delete(id: UUID) {
        try? FileManager.default.removeItem(at: fileURL(for: id))
    }

    /// Loads the single persistent personal-bot session.
    /// Falls back to the most recently updated legacy chat if migrating from multi-chat mode.
    public func loadPrimaryPersonalSession() -> SavedChatSession? {
        if let primary = load(id: Self.primaryPersonalSessionID) {
            return primary
        }
        guard let latest = listSummaries(limit: 1).first else { return nil }
        return load(id: latest.id)
    }

    public func clearPrimaryPersonalSession() {
        delete(id: Self.primaryPersonalSessionID)
    }

    /// Builds clean alternating compacted history pairs from saved transcript messages
    /// when a persisted session lacks explicit `compactedHistory`.
    public static func buildCompactedHistory(from messages: [SavedChatMessage], maxMessages: Int = 24) -> [SavedHistoryPair] {
        let converted = messages.map { FastGUIMessage(role: $0.role, text: $0.text) }
        let sanitized = AgentTurnMemoryCompactor.trimHistory(
            AgentTurnMemoryCompactor.sanitizeAlternatingHistory(converted),
            maxMessages: maxMessages
        )
        return sanitized.map { SavedHistoryPair(role: $0.role, text: $0.text) }
    }

    public func deleteAll() {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil) else {
            return
        }
        for url in files where url.pathExtension == "json" {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Exports a versioned, redacted JSON audit bundle for sharing or post-mortem inspection.
    public func exportAuditBundle(session: SavedChatSession) throws -> Data {
        struct AuditBundle: Codable {
            let schemaVersion: Int
            let exportedAt: Date
            let app: String
            let session: SavedChatSession
        }
        let redactedSession = SavedChatSession(
            id: session.id,
            title: Self.redact(session.title),
            createdAt: session.createdAt,
            updatedAt: session.updatedAt,
            messages: session.messages.map {
                SavedChatMessage(
                    id: $0.id,
                    role: $0.role,
                    text: Self.redact($0.text),
                    timestamp: $0.timestamp,
                    toolSummary: $0.toolSummary.map(Self.redact),
                    sourceBadge: $0.sourceBadge
                )
            },
            compactedHistory: session.compactedHistory.map {
                SavedHistoryPair(role: $0.role, text: Self.redact($0.text))
            },
            qualityMode: session.qualityMode,
            totalTokens: session.totalTokens
        )
        let bundle = AuditBundle(
            schemaVersion: Self.exportSchemaVersion,
            exportedAt: Date(),
            app: "FreeJump",
            session: redactedSession
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(bundle)
    }
}
