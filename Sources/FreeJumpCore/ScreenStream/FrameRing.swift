import CoreGraphics
import Foundation

public struct StreamedScreenFrame: Sendable {
    public let seq: UInt64
    public let capturedAt: TimeInterval
    public var verifiedAt: TimeInterval
    public let width: Int
    public let height: Int
    public let displayID: CGDirectDisplayID
    public let mapping: ScreenMapping
    public let changed: Bool
    public let diffScore: Double
    public let changedCells: Set<FrameCell>
    public let changedRect: CGRect?
    public let isSpinnerActive: Bool
    public let gridCols: Int
    public let gridRows: Int

    public init(
        seq: UInt64,
        capturedAt: TimeInterval,
        verifiedAt: TimeInterval? = nil,
        width: Int,
        height: Int,
        displayID: CGDirectDisplayID,
        mapping: ScreenMapping,
        changed: Bool,
        diffScore: Double,
        changedCells: Set<FrameCell>,
        changedRect: CGRect?,
        isSpinnerActive: Bool = false,
        gridCols: Int = 64,
        gridRows: Int = 40
    ) {
        self.seq = seq
        self.capturedAt = capturedAt
        self.verifiedAt = verifiedAt ?? capturedAt
        self.width = width
        self.height = height
        self.displayID = displayID
        self.mapping = mapping
        self.changed = changed
        self.diffScore = diffScore
        self.changedCells = changedCells
        self.changedRect = changedRect
        self.isSpinnerActive = isSpinnerActive
        self.gridCols = max(1, gridCols)
        self.gridRows = max(1, gridRows)
    }
}

/// Thread-safe ring buffer of timestamped screen frames with monotonic change counting,
/// async frame waiting, and cell-level stale-click checking (avoiding coarse bounding-box false positives).
public final class FrameRing: @unchecked Sendable {
    public let capacity: Int

    private let lock = NSLock()
    private var frames: [StreamedScreenFrame] = []
    private var nextSeq: UInt64 = 1
    private var changesCounter: UInt64 = 0
    private var lastChangedTimestamp: TimeInterval?
    private var waiters: [(id: UUID, minSeq: UInt64, continuation: CheckedContinuation<StreamedScreenFrame?, Never>)] = []

    public init(capacity: Int = 8) {
        self.capacity = max(1, capacity)
    }

    @discardableResult
    public func push(_ frame: StreamedScreenFrame) -> StreamedScreenFrame {
        let toWake: [CheckedContinuation<StreamedScreenFrame?, Never>]
        let assigned: StreamedScreenFrame
        lock.lock()
        let seq = max(nextSeq, frame.seq)
        nextSeq = seq + 1
        assigned = StreamedScreenFrame(
            seq: seq,
            capturedAt: frame.capturedAt,
            verifiedAt: frame.verifiedAt,
            width: frame.width,
            height: frame.height,
            displayID: frame.displayID,
            mapping: frame.mapping,
            changed: frame.changed,
            diffScore: frame.diffScore,
            changedCells: frame.changedCells,
            changedRect: frame.changedRect,
            isSpinnerActive: frame.isSpinnerActive,
            gridCols: frame.gridCols,
            gridRows: frame.gridRows
        )
        frames.append(assigned)
        if frames.count > capacity {
            frames.removeFirst(frames.count - capacity)
        }
        if assigned.changed {
            changesCounter &+= 1
            lastChangedTimestamp = assigned.capturedAt
        }
        var woke: [CheckedContinuation<StreamedScreenFrame?, Never>] = []
        var kept: [(id: UUID, minSeq: UInt64, continuation: CheckedContinuation<StreamedScreenFrame?, Never>)] = []
        for waiter in waiters {
            if assigned.seq > waiter.minSeq {
                woke.append(waiter.continuation)
            } else {
                kept.append(waiter)
            }
        }
        waiters = kept
        toWake = woke
        lock.unlock()

        for cont in toWake {
            cont.resume(returning: assigned)
        }
        return assigned
    }

    public func markVerified(at timestamp: TimeInterval) {
        lock.withLock {
            guard !frames.isEmpty else { return }
            frames[frames.count - 1].verifiedAt = max(frames[frames.count - 1].verifiedAt, timestamp)
        }
    }

    public func newest() -> StreamedScreenFrame? {
        lock.withLock { frames.last }
    }

    public func latest(_ count: Int) -> [StreamedScreenFrame] {
        guard count > 0 else { return [] }
        return lock.withLock { Array(frames.suffix(count)) }
    }

    public func changedAfter(_ timestamp: TimeInterval) -> StreamedScreenFrame? {
        lock.withLock {
            frames.first { $0.changed && $0.capturedAt > timestamp }
        }
    }

    public func changesCount() -> UInt64 {
        lock.withLock { changesCounter }
    }

    public func lastChangedAt() -> TimeInterval? {
        lock.withLock { lastChangedTimestamp }
    }

    public func reset() {
        let toCancel: [CheckedContinuation<StreamedScreenFrame?, Never>]
        lock.lock()
        frames.removeAll()
        changesCounter = 0
        lastChangedTimestamp = nil
        toCancel = waiters.map(\.continuation)
        waiters.removeAll()
        lock.unlock()
        for cont in toCancel {
            cont.resume(returning: nil)
        }
    }

    /// Cell-level stale-click guard (FreeFall PR #2218 / Issues #3212, #3496).
    /// Refuses missing references and changes near the point while ignoring changes elsewhere.
    public func isPointStale(
        globalX: Double,
        globalY: Double,
        since referenceSeq: UInt64,
        padCells: Int = 1
    ) -> Bool {
        let snapshot = lock.withLock { frames }
        guard let reference = snapshot.first(where: { $0.seq == referenceSeq }),
              reference.mapping.toShot(globalX: globalX, globalY: globalY) != nil else { return true }
        for frame in snapshot where frame.seq > referenceSeq {
            guard frame.displayID == reference.displayID, frame.mapping == reference.mapping else { return true }
            guard frame.changed else { continue }
            // If a full-frame/resize change occurred (empty changedCells with full changedRect), mark stale.
            if frame.changedCells.isEmpty {
                if let rect = frame.changedRect,
                   rect.width >= Double(frame.width) * 0.9,
                   rect.height >= Double(frame.height) * 0.9 {
                    return true
                }
                continue
            }
            guard let shot = frame.mapping.toShot(globalX: globalX, globalY: globalY) else {
                continue
            }
            let col = max(0, min(frame.gridCols - 1, Int((Double(shot.x) / Double(max(1, frame.width))) * Double(frame.gridCols))))
            let row = max(0, min(frame.gridRows - 1, Int((Double(shot.y) / Double(max(1, frame.height))) * Double(frame.gridRows))))
            for dr in -padCells...padCells {
                for dc in -padCells...padCells {
                    let c = col + dc
                    let r = row + dr
                    if c >= 0 && c < frame.gridCols && r >= 0 && r < frame.gridRows,
                       frame.changedCells.contains(FrameCell(col: c, row: r)) {
                        return true
                    }
                }
            }
        }
        return false
    }

    func windowActivity(in bounds: CGRect, since referenceSeq: UInt64) -> WindowFrameActivity? {
        let snapshot = lock.withLock { frames }
        guard let reference = snapshot.first(where: { $0.seq == referenceSeq }),
              let newest = snapshot.last else { return nil }
        let mapping = reference.mapping
        let display = CGRect(x: mapping.displayOriginX, y: mapping.displayOriginY,
                             width: mapping.displayWidthPt, height: mapping.displayHeightPt)
        guard !bounds.isEmpty, display.contains(bounds) else { return nil }
        var count: UInt64 = 0
        var lastChange: StreamedScreenFrame?
        for frame in snapshot where frame.seq > referenceSeq {
            guard frame.displayID == reference.displayID, frame.mapping == mapping else { return nil }
            guard frame.changed else { continue }
            let cellWidth = display.width / Double(frame.gridCols)
            let cellHeight = display.height / Double(frame.gridRows)
            let changedInWindow = frame.changedCells.isEmpty || frame.changedCells.contains { cell in
                bounds.intersects(CGRect(x: display.minX + Double(cell.col) * cellWidth,
                                         y: display.minY + Double(cell.row) * cellHeight,
                                         width: cellWidth, height: cellHeight))
            }
            if changedInWindow {
                count += 1
                lastChange = frame
            }
        }
        return WindowFrameActivity(
            count: count, lastChangedAt: lastChange?.capturedAt,
            spinnerActive: lastChange?.seq == newest.seq && newest.isSpinnerActive,
            hasLaterSample: lastChange.map { newest.verifiedAt > $0.capturedAt } ?? false
        )
    }

    public func waitForNextFrame(after seq: UInt64, timeout: TimeInterval) async -> StreamedScreenFrame? {
        if let existing = lock.withLock({ frames.last.flatMap { $0.seq > seq ? $0 : nil } }) {
            return existing
        }
        let waiterID = UUID()
        return await withTaskGroup(of: StreamedScreenFrame?.self) { group in
            group.addTask {
                await withCheckedContinuation { cont in
                    self.lock.lock()
                    if let latest = self.frames.last, latest.seq > seq {
                        self.lock.unlock()
                        cont.resume(returning: latest)
                    } else {
                        self.waiters.append((id: waiterID, minSeq: seq, continuation: cont))
                        self.lock.unlock()
                    }
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(max(0.01, timeout) * 1_000_000_000))
                self.cancelWaiter(id: waiterID)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private func cancelWaiter(id: UUID) {
        let cont: CheckedContinuation<StreamedScreenFrame?, Never>?
        lock.lock()
        if let idx = waiters.firstIndex(where: { $0.id == id }) {
            cont = waiters.remove(at: idx).continuation
        } else {
            cont = nil
        }
        lock.unlock()
        cont?.resume(returning: nil)
    }
}
