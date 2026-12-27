import Foundation

public struct ParallelConfig: Equatable, Sendable {
    public var isParallelEnabled: Bool
    public var maxWorkers: Int
    public var autoRunReadOnlyPlans: Bool
    public var minFreeMemoryMB: Int

    public static let `default` = ParallelConfig(
        isParallelEnabled: true,
        maxWorkers: 3,
        autoRunReadOnlyPlans: true,
        minFreeMemoryMB: 1024
    )

    public init(
        isParallelEnabled: Bool = true,
        maxWorkers: Int = 3,
        autoRunReadOnlyPlans: Bool = true,
        minFreeMemoryMB: Int = 1024
    ) {
        self.isParallelEnabled = isParallelEnabled
        self.maxWorkers = max(1, min(maxWorkers, 4))
        self.autoRunReadOnlyPlans = autoRunReadOnlyPlans
        self.minFreeMemoryMB = max(256, min(minFreeMemoryMB, 16384))
    }
}

public final class ParallelPreferences: @unchecked Sendable {
    public static let shared = ParallelPreferences()

    public static let enabledKey = "io.github.niko0xdev.freejump.parallel.enabled"
    public static let maxWorkersKey = "io.github.niko0xdev.freejump.parallel.max-workers"
    public static let autoRunReadOnlyKey = "io.github.niko0xdev.freejump.parallel.auto-run-read-only"
    public static let minFreeMemoryMBKey = "io.github.niko0xdev.freejump.parallel.min-free-memory-mb"

    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var isParallelEnabled: Bool {
        get {
            lock.withLock {
                guard defaults.object(forKey: Self.enabledKey) != nil else { return true }
                return defaults.bool(forKey: Self.enabledKey)
            }
        }
        set { lock.withLock { defaults.set(newValue, forKey: Self.enabledKey) } }
    }

    public var maxWorkers: Int {
        get {
            lock.withLock {
                guard defaults.object(forKey: Self.maxWorkersKey) != nil else { return 3 }
                return max(1, min(defaults.integer(forKey: Self.maxWorkersKey), 4))
            }
        }
        set {
            lock.withLock { defaults.set(max(1, min(newValue, 4)), forKey: Self.maxWorkersKey) }
        }
    }

    public var autoRunReadOnlyPlans: Bool {
        get {
            lock.withLock {
                guard defaults.object(forKey: Self.autoRunReadOnlyKey) != nil else { return true }
                return defaults.bool(forKey: Self.autoRunReadOnlyKey)
            }
        }
        set { lock.withLock { defaults.set(newValue, forKey: Self.autoRunReadOnlyKey) } }
    }

    public var minFreeMemoryMB: Int {
        get {
            lock.withLock {
                guard defaults.object(forKey: Self.minFreeMemoryMBKey) != nil else { return 1024 }
                return max(256, min(defaults.integer(forKey: Self.minFreeMemoryMBKey), 16384))
            }
        }
        set {
            lock.withLock { defaults.set(max(256, min(newValue, 16384)), forKey: Self.minFreeMemoryMBKey) }
        }
    }

    /// Snapshots all parallel settings so changes apply to the next plan, never mid-flight.
    public func currentConfig() -> ParallelConfig {
        lock.withLock {
            let enabled = defaults.object(forKey: Self.enabledKey) != nil ? defaults.bool(forKey: Self.enabledKey) : true
            let workers = defaults.object(forKey: Self.maxWorkersKey) != nil ? defaults.integer(forKey: Self.maxWorkersKey) : 3
            let autoRun = defaults.object(forKey: Self.autoRunReadOnlyKey) != nil ? defaults.bool(forKey: Self.autoRunReadOnlyKey) : true
            let minMem = defaults.object(forKey: Self.minFreeMemoryMBKey) != nil ? defaults.integer(forKey: Self.minFreeMemoryMBKey) : 1024
            return ParallelConfig(
                isParallelEnabled: enabled,
                maxWorkers: workers,
                autoRunReadOnlyPlans: autoRun,
                minFreeMemoryMB: minMem
            )
        }
    }
}
