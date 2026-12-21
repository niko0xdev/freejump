import Foundation

public struct MemoryExportEnvelope: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let exportedAt: Date
    public let entries: [MemoryEntry]
    public let appSeen: [AppSeenRecord]?

    public init(
        schemaVersion: Int = currentSchemaVersion,
        exportedAt: Date = Date(),
        entries: [MemoryEntry],
        appSeen: [AppSeenRecord]? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.entries = entries
        self.appSeen = appSeen
    }
}

public enum MemoryExportError: Error, Equatable, Sendable {
    case invalidJSON
    case unsupportedVersion(Int)
}

public struct MemoryImportReport: Equatable, Sendable {
    public let totalInFile: Int
    public let importedCount: Int
    public let duplicateCount: Int
    public let skippedPinnedCount: Int
    public let rejected: [(index: Int, reason: MemoryRejectionReason)]

    public init(
        totalInFile: Int,
        importedCount: Int,
        duplicateCount: Int,
        skippedPinnedCount: Int,
        rejected: [(index: Int, reason: MemoryRejectionReason)]
    ) {
        self.totalInFile = totalInFile
        self.importedCount = importedCount
        self.duplicateCount = duplicateCount
        self.skippedPinnedCount = skippedPinnedCount
        self.rejected = rejected
    }

    public static func == (lhs: MemoryImportReport, rhs: MemoryImportReport) -> Bool {
        lhs.totalInFile == rhs.totalInFile
            && lhs.importedCount == rhs.importedCount
            && lhs.duplicateCount == rhs.duplicateCount
            && lhs.skippedPinnedCount == rhs.skippedPinnedCount
            && lhs.rejected.count == rhs.rejected.count
            && zip(lhs.rejected, rhs.rejected).allSatisfy { $0.index == $1.index && $0.reason == $1.reason }
    }
}

public enum MemoryExporter {
    /// Exports active, non-deleted entries only (never pending, deleted, or rejected data).
    /// Excludes `app_seen` internals unless `includeAppSeen` is explicitly true.
    public static func export(
        from store: SharedMemoryStore,
        includeAppSeen: Bool = false,
        now: Date = Date()
    ) async throws -> Data {
        let entries = try await store.listEntries(status: .active, includeDeleted: false)
            .filter { $0.scope == .global || $0.scope == .app }
        let appSeen = includeAppSeen ? try await store.listAppSeen() : nil
        let envelope = MemoryExportEnvelope(
            schemaVersion: MemoryExportEnvelope.currentSchemaVersion,
            exportedAt: now,
            entries: entries,
            appSeen: appSeen
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(envelope)
    }
}

public enum MemoryImporter {
    public static func decodeEnvelope(from data: Data) throws -> MemoryExportEnvelope {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let envelope = try? decoder.decode(MemoryExportEnvelope.self, from: data) else {
            throw MemoryExportError.invalidJSON
        }
        guard envelope.schemaVersion == MemoryExportEnvelope.currentSchemaVersion else {
            throw MemoryExportError.unsupportedVersion(envelope.schemaVersion)
        }
        return envelope
    }

    public static func preview(
        data: Data,
        guard writeGuard: MemoryWriteGuard,
        store: SharedMemoryStore
    ) async throws -> MemoryImportReport {
        try await process(data: data, writeGuard: writeGuard, store: store, dryRun: true)
    }

    public static func importData(
        data: Data,
        writeGuard: MemoryWriteGuard,
        store: SharedMemoryStore
    ) async throws -> MemoryImportReport {
        try await process(data: data, writeGuard: writeGuard, store: store, dryRun: false)
    }

    private static func process(
        data: Data,
        writeGuard: MemoryWriteGuard,
        store: SharedMemoryStore,
        dryRun: Bool
    ) async throws -> MemoryImportReport {
        let envelope = try decodeEnvelope(from: data)
        let existingEntries = (try? await store.listEntries(status: .active, includeDeleted: false)) ?? []
        let pinnedKeys = Set(existingEntries.filter(\.pinned).map {
            "\($0.scope.rawValue)|\($0.scopeKey)|\($0.kind.rawValue)|\($0.text.lowercased())"
        })
        let existingKeys = Set(existingEntries.map {
            "\($0.scope.rawValue)|\($0.scopeKey)|\($0.kind.rawValue)|\($0.text.lowercased())"
        })

        var imported = 0
        var duplicates = 0
        var skippedPinned = 0
        var rejected: [(index: Int, reason: MemoryRejectionReason)] = []

        for (index, entry) in envelope.entries.enumerated() {
            if entry.deletedAt != nil {
                rejected.append((index: index, reason: .emptyText))
                continue
            }
            let eval = writeGuard.evaluate(
                scope: entry.scope,
                appName: entry.appName,
                bundleIdentifier: entry.scope == .app && entry.scopeKey.contains(".") ? entry.scopeKey : nil,
                kind: entry.kind,
                text: entry.text
            )
            if let reason = eval.rejectionReason {
                rejected.append((index: index, reason: reason))
                continue
            }

            let canonicalKey: String
            if entry.scope == .global {
                canonicalKey = "global"
            } else {
                let bid = entry.scopeKey.contains(".") ? entry.scopeKey : nil
                canonicalKey = SharedMemoryStore.canonicalKeySync(appName: entry.appName ?? entry.scopeKey, bundleIdentifier: bid)
            }
            let lookupKey = "\(entry.scope.rawValue)|\(canonicalKey)|\(entry.kind.rawValue)|\(eval.sanitizedText.lowercased())"
            if pinnedKeys.contains(lookupKey) {
                skippedPinned += 1
                continue
            }
            if dryRun {
                if existingKeys.contains(lookupKey) {
                    duplicates += 1
                } else {
                    imported += 1
                }
                continue
            }

            let result = await writeGuard.write(
                scope: entry.scope,
                appName: entry.appName,
                bundleIdentifier: entry.scope == .app && entry.scopeKey.contains(".") ? entry.scopeKey : nil,
                kind: entry.kind,
                text: entry.text,
                sourceBackend: entry.sourceBackend,
                source: entry.source,
                status: .active,
                pinned: entry.pinned,
                now: entry.updatedAt
            )
            switch result {
            case .saved:
                imported += 1
            case .duplicate:
                duplicates += 1
            case .rejected(let reason):
                rejected.append((index: index, reason: reason))
            }
        }

        if !dryRun, let appSeen = envelope.appSeen {
            for record in appSeen {
                guard !WindowScopeManager.isBlockedApp(bundleIdentifier: record.bundleID, appName: record.appName) else {
                    continue
                }
                try? await store.importAppSeenRecord(record)
            }
        }

        return MemoryImportReport(
            totalInFile: envelope.entries.count,
            importedCount: imported,
            duplicateCount: duplicates,
            skippedPinnedCount: skippedPinned,
            rejected: rejected
        )
    }
}
