import CoreGraphics
import Foundation

public struct FrameCell: Hashable, Sendable {
    public let col: Int
    public let row: Int

    public init(col: Int, row: Int) {
        self.col = col
        self.row = row
    }
}

public struct FrameGateResult: Equatable, Sendable {
    public let keep: Bool
    public let changed: Bool
    public let isHeartbeat: Bool
    public let diffScore: Double
    public let changedCells: Set<FrameCell>
    /// Pixel-space rectangle with exclusive right/bottom edges extended to cover the last changed cell.
    public let changedRect: CGRect?
    public let isCaretBlinkOnly: Bool
    public let isSpinnerActive: Bool

    public init(
        keep: Bool,
        changed: Bool,
        isHeartbeat: Bool,
        diffScore: Double,
        changedCells: Set<FrameCell>,
        changedRect: CGRect?,
        isCaretBlinkOnly: Bool,
        isSpinnerActive: Bool
    ) {
        self.keep = keep
        self.changed = changed
        self.isHeartbeat = isHeartbeat
        self.diffScore = diffScore
        self.changedCells = changedCells
        self.changedRect = changedRect
        self.isCaretBlinkOnly = isCaretBlinkOnly
        self.isSpinnerActive = isSpinnerActive
    }
}

/// Deterministic luma-grid change gate inspired by FreeFall's `FrameGate`.
/// Filters identical frames, suppresses blinking carets (`<= 4×48` logical px),
/// tracks cell-level changes (avoiding coarse bounding-box false stale hits),
/// keeps right/bottom edges inclusive on small crops, and detects small spinners.
public final class FrameGate: @unchecked Sendable {
    public let gridCols: Int
    public let gridRows: Int
    public let globalThreshold: Double
    public let localCellThreshold: Double
    public let heartbeatSeconds: TimeInterval
    public let caretMaxWidthPt: Double
    public let caretMaxHeightPt: Double

    private let lock = NSLock()
    private var lastGrid: [UInt8]?
    private var lastWidth: Int = 0
    private var lastHeight: Int = 0
    private var lastKeptAt: TimeInterval = -.infinity
    private var lastSpinnerRect: CGRect?
    private var spinnerStreak: Int = 0

    public init(
        gridCols: Int = 64,
        gridRows: Int = 40,
        globalThreshold: Double = 1.5,
        localCellThreshold: Double = 6.0,
        heartbeatSeconds: TimeInterval = 1.5,
        caretMaxWidthPt: Double = 4.0,
        caretMaxHeightPt: Double = 48.0
    ) {
        self.gridCols = max(1, gridCols)
        self.gridRows = max(1, gridRows)
        self.globalThreshold = max(0, globalThreshold)
        self.localCellThreshold = max(0, localCellThreshold)
        self.heartbeatSeconds = max(0.1, heartbeatSeconds)
        self.caretMaxWidthPt = max(1, caretMaxWidthPt)
        self.caretMaxHeightPt = max(1, caretMaxHeightPt)
    }

    public func reset() {
        lock.withLock {
            lastGrid = nil
            lastWidth = 0
            lastHeight = 0
            lastKeptAt = -.infinity
            lastSpinnerRect = nil
            spinnerStreak = 0
        }
    }

    public func check(
        lumaGrid: [UInt8],
        width: Int,
        height: Int,
        timestamp: TimeInterval,
        logicalWidthPt: Double? = nil,
        logicalHeightPt: Double? = nil
    ) -> FrameGateResult {
        lock.withLock {
            let expectedCount = gridCols * gridRows
            guard lumaGrid.count == expectedCount, width > 0, height > 0 else {
                return FrameGateResult(
                    keep: false,
                    changed: false,
                    isHeartbeat: false,
                    diffScore: 0,
                    changedCells: [],
                    changedRect: nil,
                    isCaretBlinkOnly: false,
                    isSpinnerActive: false
                )
            }

            // First frame or resized frame always passes.
            if lastGrid == nil || width != lastWidth || height != lastHeight {
                lastGrid = lumaGrid
                lastWidth = width
                lastHeight = height
                lastKeptAt = timestamp
                lastSpinnerRect = nil
                spinnerStreak = 0
                return FrameGateResult(
                    keep: true,
                    changed: true,
                    isHeartbeat: false,
                    diffScore: 255.0,
                    changedCells: [],
                    changedRect: CGRect(x: 0, y: 0, width: width, height: height),
                    isCaretBlinkOnly: false,
                    isSpinnerActive: false
                )
            }

            guard let prev = lastGrid else {
                return FrameGateResult(
                    keep: true, changed: true, isHeartbeat: false, diffScore: 255.0,
                    changedCells: [], changedRect: CGRect(x: 0, y: 0, width: width, height: height),
                    isCaretBlinkOnly: false, isSpinnerActive: false
                )
            }

            // Fast byte-for-byte idle check.
            if prev == lumaGrid {
                let dueHeartbeat = (timestamp - lastKeptAt) >= heartbeatSeconds
                if dueHeartbeat {
                    lastKeptAt = timestamp
                }
                spinnerStreak = 0
                lastSpinnerRect = nil
                return FrameGateResult(
                    keep: dueHeartbeat,
                    changed: false,
                    isHeartbeat: dueHeartbeat,
                    diffScore: 0,
                    changedCells: [],
                    changedRect: nil,
                    isCaretBlinkOnly: false,
                    isSpinnerActive: false
                )
            }

            var totalDiff = 0
            var changedCells = Set<FrameCell>()
            var minCol = gridCols
            var maxCol = -1
            var minRow = gridRows
            var maxRow = -1

            for row in 0..<gridRows {
                let base = row * gridCols
                for col in 0..<gridCols {
                    let idx = base + col
                    let d = abs(Int(lumaGrid[idx]) - Int(prev[idx]))
                    totalDiff += d
                    if Double(d) >= localCellThreshold {
                        changedCells.insert(FrameCell(col: col, row: row))
                        if col < minCol { minCol = col }
                        if col > maxCol { maxCol = col }
                        if row < minRow { minRow = row }
                        if row > maxRow { maxRow = row }
                    }
                }
            }

            let meanDiff = Double(totalDiff) / Double(expectedCount)
            let isBroadChange = meanDiff >= globalThreshold
            let hasLocalChange = !changedCells.isEmpty

            guard isBroadChange || hasLocalChange else {
                let dueHeartbeat = (timestamp - lastKeptAt) >= heartbeatSeconds
                if dueHeartbeat {
                    lastKeptAt = timestamp
                }
                spinnerStreak = 0
                lastSpinnerRect = nil
                return FrameGateResult(
                    keep: dueHeartbeat,
                    changed: false,
                    isHeartbeat: dueHeartbeat,
                    diffScore: meanDiff,
                    changedCells: [],
                    changedRect: nil,
                    isCaretBlinkOnly: false,
                    isSpinnerActive: false
                )
            }

            // Compute pixel-space rect with right/bottom edges extended to stay inclusive on small crops (PR #3388).
            let rect: CGRect
            if maxCol >= minCol && maxRow >= minRow {
                let cellW = Double(width) / Double(gridCols)
                let cellH = Double(height) / Double(gridRows)
                let x0 = floor(Double(minCol) * cellW)
                let y0 = floor(Double(minRow) * cellH)
                let x1 = min(Double(width), max(x0 + 1, ceil(Double(maxCol + 1) * cellW)))
                let y1 = min(Double(height), max(y0 + 1, ceil(Double(maxRow + 1) * cellH)))
                rect = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
            } else {
                rect = CGRect(x: 0, y: 0, width: width, height: height)
            }

            // Check caret blink only (tiny vertical cursor strip).
            let scaleX = (logicalWidthPt ?? Double(width)) / Double(max(1, width))
            let scaleY = (logicalHeightPt ?? Double(height)) / Double(max(1, height))
            let rectWpt = rect.width * scaleX
            let rectHpt = rect.height * scaleY
            if !isBroadChange && rectWpt <= caretMaxWidthPt && rectHpt <= caretMaxHeightPt {
                let dueHeartbeat = (timestamp - lastKeptAt) >= heartbeatSeconds
                if dueHeartbeat {
                    lastKeptAt = timestamp
                }
                return FrameGateResult(
                    keep: dueHeartbeat,
                    changed: false,
                    isHeartbeat: dueHeartbeat,
                    diffScore: meanDiff,
                    changedCells: [],
                    changedRect: nil,
                    isCaretBlinkOnly: true,
                    isSpinnerActive: false
                )
            }

            // Detect repeating small square spinner (<1% area, aspect 0.5...2.0, >= 3 frames).
            let totalArea = Double(max(1, width * height))
            let areaShare = (rect.width * rect.height) / totalArea
            let aspect = rect.width / max(1.0, rect.height)
            var spinnerActive = false
            if areaShare > 0 && areaShare < 0.01 && (0.5...2.0).contains(aspect) {
                if let prevRect = lastSpinnerRect, prevRect.intersects(rect.insetBy(dx: -8, dy: -8)) {
                    spinnerStreak += 1
                } else {
                    spinnerStreak = 1
                }
                lastSpinnerRect = rect
                spinnerActive = spinnerStreak >= 3
            } else {
                spinnerStreak = 0
                lastSpinnerRect = nil
            }

            lastGrid = lumaGrid
            lastKeptAt = timestamp
            return FrameGateResult(
                keep: true,
                changed: true,
                isHeartbeat: false,
                diffScore: meanDiff,
                changedCells: changedCells,
                changedRect: rect,
                isCaretBlinkOnly: false,
                isSpinnerActive: spinnerActive
            )
        }
    }

    /// Computes a compact pixel-space rect directly from a bounding grid with right/bottom edges guaranteed inclusive.
    public static func inclusiveRect(
        minCol: Int,
        maxCol: Int,
        minRow: Int,
        maxRow: Int,
        gridCols: Int,
        gridRows: Int,
        width: Int,
        height: Int
    ) -> CGRect {
        let cellW = Double(width) / Double(max(1, gridCols))
        let cellH = Double(height) / Double(max(1, gridRows))
        let x0 = max(0, floor(Double(minCol) * cellW))
        let y0 = max(0, floor(Double(minRow) * cellH))
        let x1 = min(Double(width), max(x0 + 1, ceil(Double(maxCol + 1) * cellW)))
        let y1 = min(Double(height), max(y0 + 1, ceil(Double(maxRow + 1) * cellH)))
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// Downsamples a CGImage into a `cols × rows` 8-bit grayscale luma grid (sub-millisecond).
    public static func extractLumaGrid(from cgImage: CGImage, cols: Int = 64, rows: Int = 40) -> [UInt8]? {
        let count = cols * rows
        var buffer = [UInt8](repeating: 0, count: count)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &buffer,
            width: cols,
            height: rows,
            bitsPerComponent: 8,
            bytesPerRow: cols,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: cols, height: rows))
        return buffer
    }
}
