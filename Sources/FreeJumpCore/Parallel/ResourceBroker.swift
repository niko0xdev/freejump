import Darwin
import Foundation

public enum ResourceBrokerError: String, Error, Equatable, Sendable {
    case cancelled = "broker_cancelled"
    case insufficientMemory = "insufficient_free_memory"
    case workerCapReached = "worker_cap_reached"
    case leaseTimeout = "lease_timeout"
}

public enum ResourceLeaseKind: String, Codable, Equatable, Sendable {
    case workerSlot = "worker_slot"
    case cliProcess = "cli_process"
    case foreground = "foreground"
    case windowRead = "window_read"
    case windowWrite = "window_write"
    case providerSlot = "provider_slot"
}

/// Zero-content lease event record (never contains window titles, prompts, or screen text).
public struct ResourceBrokerLogEntry: Equatable, Sendable {
    public let workerID: String
    public let resource: ResourceLeaseKind
    public let resourceKey: String?
    public let event: String // "acquired" | "released" | "refused" | "cancelled"
    public let waitMs: Double
    public let timestamp: Date

    public init(
        workerID: String,
        resource: ResourceLeaseKind,
        resourceKey: String? = nil,
        event: String,
        waitMs: Double = 0,
        timestamp: Date = Date()
    ) {
        self.workerID = workerID
        self.resource = resource
        self.resourceKey = resourceKey
        self.event = event
        self.waitMs = waitMs
        self.timestamp = timestamp
    }
}

/// Coordinates exclusive foreground GUI leases, shared-read / exclusive-write per-window leases,
/// worker/CLI/provider concurrency caps, rate-limit backoff, and free-memory guards.
/// Lock ordering guarantee: combined acquisition always acquires `foreground` BEFORE any window lease.
public actor ResourceBroker {
    private struct Waiter {
        let id: UUID
        let workerID: String
        let enqueuedAt: ContinuousClock.Instant
        let continuation: CheckedContinuation<Void, Error>
    }

    private struct WindowState {
        var readers: Set<String> = []
        var writer: String? = nil
        var queue: [(isWrite: Bool, waiter: Waiter)] = []
    }

    public private(set) var maxWorkers: Int
    public private(set) var maxCLIProcesses: Int
    public private(set) var maxProviderConcurrency: Int
    public private(set) var minFreeMemoryMB: Int
    private let freeMemoryMBProvider: @Sendable () -> Int
    private let clock = ContinuousClock()

    private var activeWorkers: Set<String> = []
    private var workerWaiters: [Waiter] = []

    private var activeCLIWorkers: Set<String> = []
    private var cliWaiters: [Waiter] = []

    private var foregroundHolder: String? = nil
    private var foregroundQueue: [Waiter] = []

    private var windows: [String: WindowState] = [:]

    private var activeProviderCounts: [String: Int] = [:]
    private var providerQueues: [String: [Waiter]] = [:]
    private var providerBackoffUntil: [String: Date] = [:]

    private var leaseLog: [ResourceBrokerLogEntry] = []
    private let maxLogEntries = 500

    public init(
        maxWorkers: Int = 3,
        maxCLIProcesses: Int = 2,
        maxProviderConcurrency: Int = 3,
        minFreeMemoryMB: Int = 1024,
        freeMemoryMBProvider: @escaping @Sendable () -> Int = { ResourceBroker.systemFreeMemoryMB() }
    ) {
        self.maxWorkers = max(1, min(maxWorkers, 4))
        self.maxCLIProcesses = max(1, maxCLIProcesses)
        self.maxProviderConcurrency = max(1, maxProviderConcurrency)
        self.minFreeMemoryMB = max(0, minFreeMemoryMB)
        self.freeMemoryMBProvider = freeMemoryMBProvider
    }

    public func reconfigure(config: ParallelConfig) {
        self.maxWorkers = config.maxWorkers
        self.minFreeMemoryMB = config.minFreeMemoryMB
    }

    public func currentForegroundHolder() -> String? { foregroundHolder }
    public func activeWorkerCount() -> Int { activeWorkers.count }
    public func logs() -> [ResourceBrokerLogEntry] { leaseLog }
    public func clearLogs() { leaseLog.removeAll() }

    private func record(workerID: String, resource: ResourceLeaseKind, key: String? = nil, event: String, waitMs: Double = 0) {
        leaseLog.append(ResourceBrokerLogEntry(
            workerID: workerID,
            resource: resource,
            resourceKey: key,
            event: event,
            waitMs: waitMs
        ))
        if leaseLog.count > maxLogEntries {
            leaseLog.removeFirst(leaseLog.count - maxLogEntries)
        }
    }

    private func elapsedMs(since start: ContinuousClock.Instant) -> Double {
        let d = start.duration(to: clock.now)
        return Double(d.components.seconds) * 1000.0 + Double(d.components.attoseconds) / 1e15
    }

    // MARK: - Worker Slot & Memory Guard

    public func acquireWorkerSlot(workerID: String) async throws {
        guard !Task.isCancelled else { throw ResourceBrokerError.cancelled }
        let freeMB = freeMemoryMBProvider()
        if minFreeMemoryMB > 0 && freeMB < minFreeMemoryMB {
            record(workerID: workerID, resource: .workerSlot, event: "refused")
            throw ResourceBrokerError.insufficientMemory
        }
        if activeWorkers.contains(workerID) { return }
        if activeWorkers.count < maxWorkers && workerWaiters.isEmpty {
            activeWorkers.insert(workerID)
            record(workerID: workerID, resource: .workerSlot, event: "acquired")
            return
        }
        let start = clock.now
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            workerWaiters.append(Waiter(id: UUID(), workerID: workerID, enqueuedAt: start, continuation: cont))
        }
        if Task.isCancelled {
            releaseWorkerSlot(workerID: workerID)
            throw ResourceBrokerError.cancelled
        }
    }

    public func releaseWorkerSlot(workerID: String) {
        guard activeWorkers.remove(workerID) != nil else { return }
        record(workerID: workerID, resource: .workerSlot, event: "released")
        while activeWorkers.count < maxWorkers && !workerWaiters.isEmpty {
            let next = workerWaiters.removeFirst()
            activeWorkers.insert(next.workerID)
            record(workerID: next.workerID, resource: .workerSlot, event: "acquired", waitMs: elapsedMs(since: next.enqueuedAt))
            next.continuation.resume()
        }
    }

    // MARK: - CLI Process Cap

    public func acquireCLISlot(workerID: String) async throws {
        guard !Task.isCancelled else { throw ResourceBrokerError.cancelled }
        if activeCLIWorkers.contains(workerID) { return }
        if activeCLIWorkers.count < maxCLIProcesses && cliWaiters.isEmpty {
            activeCLIWorkers.insert(workerID)
            record(workerID: workerID, resource: .cliProcess, event: "acquired")
            return
        }
        let start = clock.now
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            cliWaiters.append(Waiter(id: UUID(), workerID: workerID, enqueuedAt: start, continuation: cont))
        }
    }

    public func releaseCLISlot(workerID: String) {
        guard activeCLIWorkers.remove(workerID) != nil else { return }
        record(workerID: workerID, resource: .cliProcess, event: "released")
        while activeCLIWorkers.count < maxCLIProcesses && !cliWaiters.isEmpty {
            let next = cliWaiters.removeFirst()
            activeCLIWorkers.insert(next.workerID)
            record(workerID: next.workerID, resource: .cliProcess, event: "acquired", waitMs: elapsedMs(since: next.enqueuedAt))
            next.continuation.resume()
        }
    }

    // MARK: - Exclusive Foreground Lease

    public func acquireForeground(workerID: String) async throws {
        guard !Task.isCancelled else { throw ResourceBrokerError.cancelled }
        if foregroundHolder == workerID { return }
        if foregroundHolder == nil && foregroundQueue.isEmpty {
            foregroundHolder = workerID
            record(workerID: workerID, resource: .foreground, event: "acquired")
            return
        }
        let start = clock.now
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            foregroundQueue.append(Waiter(id: UUID(), workerID: workerID, enqueuedAt: start, continuation: cont))
        }
    }

    public func releaseForeground(workerID: String) {
        guard foregroundHolder == workerID else { return }
        foregroundHolder = nil
        record(workerID: workerID, resource: .foreground, event: "released")
        if !foregroundQueue.isEmpty {
            let next = foregroundQueue.removeFirst()
            foregroundHolder = next.workerID
            record(workerID: next.workerID, resource: .foreground, event: "acquired", waitMs: elapsedMs(since: next.enqueuedAt))
            next.continuation.resume()
        }
    }

    // MARK: - Per-Window Read/Write Leases (FIFO, shared readers, exclusive writers)

    public func acquireWindowRead(windowKey: String, workerID: String) async throws {
        guard !Task.isCancelled else { throw ResourceBrokerError.cancelled }
        var st = windows[windowKey] ?? WindowState()
        if st.readers.contains(workerID) || st.writer == workerID { return }
        if st.writer == nil && st.queue.isEmpty {
            st.readers.insert(workerID)
            windows[windowKey] = st
            record(workerID: workerID, resource: .windowRead, key: windowKey, event: "acquired")
            return
        }
        let start = clock.now
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            st.queue.append((isWrite: false, waiter: Waiter(id: UUID(), workerID: workerID, enqueuedAt: start, continuation: cont)))
            windows[windowKey] = st
        }
    }

    public func acquireWindowWrite(windowKey: String, workerID: String) async throws {
        guard !Task.isCancelled else { throw ResourceBrokerError.cancelled }
        var st = windows[windowKey] ?? WindowState()
        if st.writer == workerID { return }
        if st.writer == nil && st.readers.isEmpty && st.queue.isEmpty {
            st.writer = workerID
            windows[windowKey] = st
            record(workerID: workerID, resource: .windowWrite, key: windowKey, event: "acquired")
            return
        }
        let start = clock.now
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            st.queue.append((isWrite: true, waiter: Waiter(id: UUID(), workerID: workerID, enqueuedAt: start, continuation: cont)))
            windows[windowKey] = st
        }
    }

    /// Deadlock-free combined acquisition: always acquires `foreground` BEFORE per-window lease.
    public func acquireForegroundAndWindow(windowKey: String, workerID: String, exclusiveWrite: Bool) async throws {
        guard !Task.isCancelled else { throw ResourceBrokerError.cancelled }
        try await acquireForeground(workerID: workerID)
        do {
            if exclusiveWrite {
                try await acquireWindowWrite(windowKey: windowKey, workerID: workerID)
            } else {
                try await acquireWindowRead(windowKey: windowKey, workerID: workerID)
            }
        } catch {
            releaseForeground(workerID: workerID)
            throw error
        }
    }

    public func releaseWindow(windowKey: String, workerID: String) {
        guard var st = windows[windowKey] else { return }
        var released = false
        if st.writer == workerID {
            st.writer = nil
            released = true
            record(workerID: workerID, resource: .windowWrite, key: windowKey, event: "released")
        } else if st.readers.remove(workerID) != nil {
            released = true
            record(workerID: workerID, resource: .windowRead, key: windowKey, event: "released")
        }
        guard released else { return }
        drainWindowQueue(windowKey: windowKey, state: &st)
        if st.writer == nil && st.readers.isEmpty && st.queue.isEmpty {
            windows.removeValue(forKey: windowKey)
        } else {
            windows[windowKey] = st
        }
    }

    private func drainWindowQueue(windowKey: String, state st: inout WindowState) {
        guard st.writer == nil else { return }
        while let head = st.queue.first {
            if head.isWrite {
                if st.readers.isEmpty {
                    let item = st.queue.removeFirst()
                    st.writer = item.waiter.workerID
                    record(workerID: item.waiter.workerID, resource: .windowWrite, key: windowKey, event: "acquired", waitMs: elapsedMs(since: item.waiter.enqueuedAt))
                    item.waiter.continuation.resume()
                }
                break
            } else {
                let item = st.queue.removeFirst()
                st.readers.insert(item.waiter.workerID)
                record(workerID: item.waiter.workerID, resource: .windowRead, key: windowKey, event: "acquired", waitMs: elapsedMs(since: item.waiter.enqueuedAt))
                item.waiter.continuation.resume()
            }
        }
    }

    // MARK: - Provider Concurrency & Rate-Limit Backoff

    public func recordRateLimit(providerKey: String, retryAfterSeconds: TimeInterval) {
        let clamped = max(0.05, min(retryAfterSeconds, 60))
        providerBackoffUntil[providerKey] = Date().addingTimeInterval(clamped)
    }

    public func acquireProviderSlot(providerKey: String, workerID: String) async throws {
        guard !Task.isCancelled else { throw ResourceBrokerError.cancelled }
        if let until = providerBackoffUntil[providerKey] {
            let remaining = until.timeIntervalSinceNow
            if remaining > 0 {
                try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            }
        }
        let current = activeProviderCounts[providerKey] ?? 0
        if current < maxProviderConcurrency && (providerQueues[providerKey]?.isEmpty ?? true) {
            activeProviderCounts[providerKey] = current + 1
            record(workerID: workerID, resource: .providerSlot, key: providerKey, event: "acquired")
            return
        }
        let start = clock.now
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            providerQueues[providerKey, default: []].append(Waiter(id: UUID(), workerID: workerID, enqueuedAt: start, continuation: cont))
        }
    }

    public func releaseProviderSlot(providerKey: String, workerID: String) {
        let current = activeProviderCounts[providerKey] ?? 0
        if current <= 1 {
            activeProviderCounts.removeValue(forKey: providerKey)
        } else {
            activeProviderCounts[providerKey] = current - 1
        }
        record(workerID: workerID, resource: .providerSlot, key: providerKey, event: "released")
        while (activeProviderCounts[providerKey] ?? 0) < maxProviderConcurrency,
              var q = providerQueues[providerKey], !q.isEmpty {
            let next = q.removeFirst()
            if q.isEmpty { providerQueues.removeValue(forKey: providerKey) } else { providerQueues[providerKey] = q }
            activeProviderCounts[providerKey, default: 0] += 1
            record(workerID: next.workerID, resource: .providerSlot, key: providerKey, event: "acquired", waitMs: elapsedMs(since: next.enqueuedAt))
            next.continuation.resume()
        }
    }

    // MARK: - Cleanup & Cancellation

    func cancelPendingAcquisitions(forWorker workerID: String) {
        cancelWaiters(&workerWaiters, workerID: workerID, resource: .workerSlot)
        cancelWaiters(&cliWaiters, workerID: workerID, resource: .cliProcess)
        cancelWaiters(&foregroundQueue, workerID: workerID, resource: .foreground)
        for key in Array(windows.keys) {
            guard var st = windows[key] else { continue }
            var kept: [(isWrite: Bool, waiter: Waiter)] = []
            for item in st.queue {
                if item.waiter.workerID == workerID {
                    record(workerID: workerID, resource: item.isWrite ? .windowWrite : .windowRead, key: key, event: "cancelled")
                    item.waiter.continuation.resume(throwing: ResourceBrokerError.cancelled)
                } else {
                    kept.append(item)
                }
            }
            st.queue = kept
            windows[key] = st
        }
        for key in Array(providerQueues.keys) {
            var q = providerQueues[key] ?? []
            cancelWaiters(&q, workerID: workerID, resource: .providerSlot, key: key)
            if q.isEmpty { providerQueues.removeValue(forKey: key) } else { providerQueues[key] = q }
        }
    }

    public func releaseAll(forWorker workerID: String) {
        cancelPendingAcquisitions(forWorker: workerID)
        for key in Array(windows.keys) {
            releaseWindow(windowKey: key, workerID: workerID)
        }
        releaseForeground(workerID: workerID)
        releaseCLISlot(workerID: workerID)
        releaseWorkerSlot(workerID: workerID)
    }

    public func cancelAll() {
        let allWorkers = activeWorkers
        let allCLI = activeCLIWorkers
        let fg = foregroundHolder
        let winKeys = Array(windows.keys)

        failAllWaiters(&workerWaiters, resource: .workerSlot)
        failAllWaiters(&cliWaiters, resource: .cliProcess)
        failAllWaiters(&foregroundQueue, resource: .foreground)
        for key in winKeys {
            if var st = windows[key] {
                for item in st.queue {
                    record(workerID: item.waiter.workerID, resource: item.isWrite ? .windowWrite : .windowRead, key: key, event: "cancelled")
                    item.waiter.continuation.resume(throwing: ResourceBrokerError.cancelled)
                }
                st.queue = []
                st.readers = []
                st.writer = nil
                windows.removeValue(forKey: key)
            }
        }
        for (key, var q) in providerQueues {
            failAllWaiters(&q, resource: .providerSlot, key: key)
        }
        providerQueues.removeAll()
        activeProviderCounts.removeAll()
        foregroundHolder = nil
        activeCLIWorkers.removeAll()
        activeWorkers.removeAll()

        if let fg { record(workerID: fg, resource: .foreground, event: "released") }
        for w in allCLI { record(workerID: w, resource: .cliProcess, event: "released") }
        for w in allWorkers { record(workerID: w, resource: .workerSlot, event: "released") }
    }

    private func cancelWaiters(_ list: inout [Waiter], workerID: String, resource: ResourceLeaseKind, key: String? = nil) {
        var kept: [Waiter] = []
        for w in list {
            if w.workerID == workerID {
                record(workerID: workerID, resource: resource, key: key, event: "cancelled")
                w.continuation.resume(throwing: ResourceBrokerError.cancelled)
            } else {
                kept.append(w)
            }
        }
        list = kept
    }

    private func failAllWaiters(_ list: inout [Waiter], resource: ResourceLeaseKind, key: String? = nil) {
        let items = list
        list = []
        for w in items {
            record(workerID: w.workerID, resource: resource, key: key, event: "cancelled")
            w.continuation.resume(throwing: ResourceBrokerError.cancelled)
        }
    }

    /// Reads available macOS RAM (free + inactive pages) in MiB using `host_statistics64`.
    public static func systemFreeMemoryMB() -> Int {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let kerr = withUnsafeMutablePointer(to: &stats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(host, HOST_VM_INFO64, intPtr, &count)
            }
        }
        guard kerr == KERN_SUCCESS else { return 2048 }
        var pageSize: vm_size_t = 0
        host_page_size(host, &pageSize)
        let availableBytes = UInt64(stats.free_count + stats.inactive_count) * UInt64(pageSize)
        return Int(availableBytes / (1024 * 1024))
    }
}
