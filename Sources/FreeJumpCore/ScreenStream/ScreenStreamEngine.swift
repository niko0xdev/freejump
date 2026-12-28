import AppKit
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
@preconcurrency import ScreenCaptureKit

/// Continuous native ScreenCaptureKit stream with `FrameGate` + `FrameRing` (4 FPS, 1280px max edge).
/// Runs strictly on a dedicated serial background queue (never blocking `@MainActor`),
/// auto-pauses after idle timeout (PR #1698), and retries after system stream stop (PR #1847).
public final class ScreenStreamEngine: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    public static let shared = ScreenStreamEngine()

    public let ring = FrameRing(capacity: 8)
    public let gate = FrameGate()
    public let maxFPS: Double
    public let maxEdge: Int
    public let idleStopSeconds: TimeInterval

    private let stateLock = NSLock()
    private let sampleQueue = DispatchQueue(label: "freejump.screen.stream", qos: .userInitiated)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private var stream: SCStream?
    private var activeDisplayID: CGDirectDisplayID = CGMainDisplayID()
    private var activeBounds: CGRect = .zero
    private var activeUserCount: Int = 0
    private var isStarting = false
    private var idleStopWorkItem: DispatchWorkItem?
    private var restartAttempts = 0
    private var lastErrorMessage: String?

    public init(
        maxFPS: Double = 4.0,
        maxEdge: Int = 1280,
        idleStopSeconds: TimeInterval = 10.0
    ) {
        self.maxFPS = max(1.0, min(maxFPS, 10.0))
        self.maxEdge = max(320, min(maxEdge, 1920))
        self.idleStopSeconds = max(1.0, idleStopSeconds)
        super.init()
    }

    public func beginActiveUse() {
        let shouldStart: Bool
        let targetDisplay: CGDirectDisplayID
        stateLock.lock()
        idleStopWorkItem?.cancel()
        idleStopWorkItem = nil
        activeUserCount += 1
        targetDisplay = AgentScreenManager.shared.activeSnapshot()?.displayID ?? CGMainDisplayID()
        let needsSwitch = (stream != nil && activeDisplayID != targetDisplay)
        shouldStart = (stream == nil && !isStarting) || needsSwitch
        if shouldStart {
            isStarting = true
            restartAttempts = 0
        }
        stateLock.unlock()

        if shouldStart {
            Task.detached(priority: .utility) { [weak self] in
                await self?.startStream(for: targetDisplay)
            }
        }
    }

    public func endActiveUse() {
        stateLock.lock()
        activeUserCount = max(0, activeUserCount - 1)
        guard activeUserCount == 0 else {
            stateLock.unlock()
            return
        }
        idleStopWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task.detached(priority: .utility) { [weak self] in
                await self?.stopStreamIfIdle()
            }
        }
        idleStopWorkItem = item
        stateLock.unlock()
        sampleQueue.asyncAfter(deadline: .now() + idleStopSeconds, execute: item)
    }

    public func lastError() -> String? {
        stateLock.withLock { lastErrorMessage }
    }

    public func stopNow() {
        stateLock.lock()
        idleStopWorkItem?.cancel()
        idleStopWorkItem = nil
        activeUserCount = 0
        let existing = stream
        stream = nil
        isStarting = false
        stateLock.unlock()
        if let existing {
            Task.detached(priority: .utility) {
                try? await existing.stopCapture()
            }
        }
    }

    private func stopStreamIfIdle() async {
        let existing: SCStream? = stateLock.withLock {
            guard activeUserCount == 0 else { return nil }
            let s = stream
            stream = nil
            isStarting = false
            return s
        }
        if let existing {
            try? await existing.stopCapture()
        }
    }

    private func startStream(for displayID: CGDirectDisplayID) async {
        guard CGPreflightScreenCaptureAccess() else {
            stateLock.withLock {
                isStarting = false
                lastErrorMessage = "Screen Recording permission not granted."
            }
            return
        }
        let previous: SCStream? = stateLock.withLock {
            let s = stream
            stream = nil
            return s
        }
        if let previous {
            try? await previous.stopCapture()
        }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) else {
                stateLock.withLock {
                    isStarting = false
                    lastErrorMessage = "No shareable display found."
                }
                return
            }

            let ownPID = ProcessInfo.processInfo.processIdentifier
            let excludedApps = content.applications.filter {
                $0.processID == ownPID || WindowScopeManager.isBlockedByPolicyOrDefault(
                    bundleIdentifier: $0.bundleIdentifier, appName: $0.applicationName
                )
            }

            let filter = SCContentFilter(display: scDisplay, excludingApplications: excludedApps, exceptingWindows: [])
            let bounds = CGDisplayBounds(scDisplay.displayID)
            let scale = min(1.0, Double(maxEdge) / max(1.0, Double(bounds.width)))
            let outW = max(1, Int((Double(bounds.width) * scale).rounded()))
            let outH = max(1, Int((Double(bounds.height) * scale).rounded()))

            let cfg = SCStreamConfiguration()
            cfg.width = outW
            cfg.height = outH
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, Int(maxFPS.rounded()))))
            cfg.queueDepth = 3
            cfg.showsCursor = false
            cfg.pixelFormat = kCVPixelFormatType_32BGRA

            let newStream = SCStream(filter: filter, configuration: cfg, delegate: self)
            try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
            try await newStream.startCapture()

            stateLock.withLock {
                gate.reset()
                ring.reset()
                self.stream = newStream
                self.activeDisplayID = scDisplay.displayID
                self.activeBounds = bounds
                self.isStarting = false
                self.lastErrorMessage = nil
                self.restartAttempts = 0
            }
        } catch {
            stateLock.withLock {
                self.isStarting = false
                self.lastErrorMessage = error.localizedDescription
            }
        }
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              attachments.first?[.status] as? Int == SCFrameStatus.complete.rawValue else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let now = ProcessInfo.processInfo.systemUptime
        let target: (CGDirectDisplayID, CGRect)? = stateLock.withLock {
            guard self.stream === stream else { return nil }
            return (activeDisplayID, activeBounds)
        }
        guard let (displayID, bounds) = target else { return }

        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = ciImage.extent
        guard extent.width > 0, extent.height > 0 else { return }
        guard let cgImage = ciContext.createCGImage(ciImage, from: extent) else { return }
        guard let lumaGrid = FrameGate.extractLumaGrid(from: cgImage, cols: gate.gridCols, rows: gate.gridRows) else { return }

        stateLock.lock()
        defer { stateLock.unlock() }
        guard self.stream === stream else { return }
        let gateRes = gate.check(
            lumaGrid: lumaGrid,
            width: cgImage.width,
            height: cgImage.height,
            timestamp: now,
            logicalWidthPt: Double(bounds.width),
            logicalHeightPt: Double(bounds.height)
        )
        guard gateRes.keep else {
            ring.markVerified(at: now)
            return
        }

        autoreleasepool {
            let mapping = ScreenMapping(
                shotWidth: cgImage.width,
                shotHeight: cgImage.height,
                displayOriginX: Double(bounds.minX),
                displayOriginY: Double(bounds.minY),
                displayWidthPt: Double(bounds.width),
                displayHeightPt: Double(bounds.height)
            )
            let frame = StreamedScreenFrame(
                seq: 0,
                capturedAt: now,
                verifiedAt: now,
                width: cgImage.width,
                height: cgImage.height,
                displayID: displayID,
                mapping: mapping,
                changed: gateRes.changed,
                diffScore: gateRes.diffScore,
                changedCells: gateRes.changedCells,
                changedRect: gateRes.changedRect,
                isSpinnerActive: gateRes.isSpinnerActive,
                gridCols: gate.gridCols,
                gridRows: gate.gridRows
            )
            ring.push(frame)
        }
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        let shouldRestart: Bool
        let targetDisplay: CGDirectDisplayID
        stateLock.lock()
        lastErrorMessage = error.localizedDescription
        if self.stream === stream {
            self.stream = nil
        }
        if activeUserCount > 0 && restartAttempts < 3 && !isStarting {
            restartAttempts += 1
            isStarting = true
            shouldRestart = true
            targetDisplay = activeDisplayID
        } else {
            shouldRestart = false
            targetDisplay = activeDisplayID
        }
        stateLock.unlock()

        if shouldRestart {
            Task.detached(priority: .utility) { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                await self?.startStream(for: targetDisplay)
            }
        }
    }
}
