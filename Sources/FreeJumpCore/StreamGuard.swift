import Foundation

/// Ensures streamed command lines execute at most once even across reconnects,
/// duplicate chunks, out-of-order deliveries, or retried attempts.
/// Clean-room Swift port inspired by FreeFall's `brain/stream_guard.py`.
public struct StreamGuard: Sendable {
    public static let maxPendingChunks = 256

    public private(set) var emittedText = ""
    public private(set) var attempt = 0
    public private(set) var repeatsDropped = 0
    public private(set) var reorderedChunks = 0
    public private(set) var restarts = 0
    public private(set) var divergedReason: String?

    private var currentAttemptText = ""
    private var pending: [Int: String] = [:]

    public init() {}

    public var isDiverged: Bool { divergedReason != nil }
    public var pendingCount: Int { pending.count }

    /// Feeds an unindexed delta chunk (plain streaming transport).
    public mutating func feed(_ chunk: String) -> String {
        guard divergedReason == nil else { return "" }
        currentAttemptText.append(chunk)
        return emitNewSuffix()
    }

    /// Feeds an indexed delta chunk belonging to a specific retry/reconnect attempt.
    /// Returns only the contiguous suffix beyond what has already been emitted.
    public mutating func feed(text: String, offset: Int, attempt chunkAttempt: Int) -> String {
        guard divergedReason == nil else { return "" }
        if chunkAttempt < attempt {
            repeatsDropped += 1
            return ""
        }
        if chunkAttempt > attempt {
            attempt = chunkAttempt
            restarts += 1
            currentAttemptText = ""
            pending.removeAll(keepingCapacity: true)
        }
        guard offset >= 0 else {
            return stop(reason: "Chunk carried a negative offset.")
        }
        let chunkCount = text.count
        let end = offset + chunkCount
        let have = currentAttemptText.count

        if end <= have {
            let existing = slice(currentAttemptText, start: offset, length: chunkCount)
            if existing != text {
                return stop(reason: "Conflicting text received for an already emitted segment.")
            }
            repeatsDropped += 1
            return ""
        }

        if offset > have {
            if let existing = pending[offset] {
                if existing != text {
                    return stop(reason: "Conflicting out-of-order chunks at offset \(offset).")
                }
                repeatsDropped += 1
                return ""
            }
            guard pending.count < Self.maxPendingChunks else {
                return stop(reason: "Too many out-of-order chunks buffered.")
            }
            pending[offset] = text
            reorderedChunks += 1
            return ""
        }

        let overlapLen = have - offset
        let existingTail = slice(currentAttemptText, start: offset, length: overlapLen)
        let incomingHead = String(text.prefix(overlapLen))
        if existingTail != incomingHead {
            return stop(reason: "Overlapping chunk disagreed with previously received text.")
        }
        currentAttemptText.append(String(text.dropFirst(overlapLen)))
        drainPending()
        return emitNewSuffix()
    }

    private mutating func drainPending() {
        while !pending.isEmpty && divergedReason == nil {
            let have = currentAttemptText.count
            let ready = pending.keys.filter { $0 <= have }.sorted()
            guard !ready.isEmpty else { return }
            for offset in ready {
                guard let chunk = pending.removeValue(forKey: offset) else { continue }
                let currentLen = currentAttemptText.count
                if offset + chunk.count <= currentLen {
                    if slice(currentAttemptText, start: offset, length: chunk.count) != chunk {
                        _ = stop(reason: "Buffered chunk disagreed with assembled reply.")
                        return
                    }
                    continue
                }
                let overlap = currentLen - offset
                if slice(currentAttemptText, start: offset, length: overlap) != String(chunk.prefix(overlap)) {
                    _ = stop(reason: "Buffered overlapping chunk disagreed with assembled reply.")
                    return
                }
                currentAttemptText.append(String(chunk.dropFirst(overlap)))
            }
        }
    }

    private mutating func emitNewSuffix() -> String {
        guard divergedReason == nil else { return "" }
        let emittedCount = emittedText.count
        let currentCount = currentAttemptText.count
        if currentCount <= emittedCount {
            if !emittedText.hasPrefix(currentAttemptText) {
                return stop(reason: "Restarted reply diverged from lines that already ran.")
            }
            return ""
        }
        if !currentAttemptText.hasPrefix(emittedText) {
            return stop(reason: "Restarted reply diverged from lines that already ran.")
        }
        let suffix = String(currentAttemptText.dropFirst(emittedCount))
        emittedText = currentAttemptText
        return suffix
    }

    private mutating func stop(reason: String) -> String {
        divergedReason = reason
        pending.removeAll()
        return ""
    }

    private func slice(_ string: String, start: Int, length: Int) -> String {
        guard length > 0, start >= 0, start + length <= string.count else { return "" }
        let s = string.index(string.startIndex, offsetBy: start)
        let e = string.index(s, offsetBy: length)
        return String(string[s..<e])
    }
}
