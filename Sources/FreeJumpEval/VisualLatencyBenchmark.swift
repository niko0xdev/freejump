import AppKit
import CoreImage
import FreeJumpCore
import ScreenCaptureKit

/// Real WindowServer capture of a window owned by this process. The click invokes
/// the fixture button locally, so the test never posts a system mouse event.
@MainActor
enum VisualLatencyBenchmark {
    private enum BenchmarkError: Error {
        case missingPermission, missingWindow, noMatchingFrame, redactionFailed
    }

    private struct Sample: Codable {
        let mode: String
        let clickToUIReadyMs: Double
        let uiReadyToCaptureMs: Double
        let privacyAndEncodeMs: Double
        let clickToFilteredFrameMs: Double
    }

    private struct Timing: Codable {
        let medianMs: Double
        let p95Ms: Double

        init(_ samples: [Double]) {
            let values = samples.sorted()
            medianMs = (values[(values.count - 1) / 2] + values[values.count / 2]) / 2
            p95Ms = values[Int(ceil(0.95 * Double(values.count))) - 1]
        }
    }

    private struct Report: Codable {
        let fps: Int
        let pairs: Int
        let snapshot: Timing
        let stream: Timing
        let samples: [Sample]
    }

    @MainActor
    private final class Fixture: NSObject {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 360),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        let surface = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        let button = NSButton()
        var alternate = false
        var readyAt: TimeInterval = 0
        let clock = ProcessInfo.processInfo

        override init() {
            super.init()
            window.title = "FreeJump Visual Latency Fixture"
            window.isReleasedWhenClosed = false
            window.level = .floating
            window.center()
            surface.wantsLayer = true
            surface.layer?.backgroundColor = NSColor.red.cgColor
            window.contentView = surface
            let label = NSTextField(labelWithString: "fixture@example.com")
            label.font = .systemFont(ofSize: 24, weight: .bold)
            label.textColor = .white
            label.frame = NSRect(x: 20, y: 290, width: 420, height: 34)
            surface.addSubview(label)
            button.title = "Change fixture"
            button.target = self
            button.action = #selector(change)
            button.frame = NSRect(x: 20, y: 20, width: 140, height: 30)
            surface.addSubview(button)
            window.orderFrontRegardless()
        }

        func click() {
            button.sendAction(#selector(change), to: self)
        }

        @objc private func change() {
            alternate.toggle()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            surface.layer?.backgroundColor = (alternate ? NSColor.blue : NSColor.red).cgColor
            CATransaction.commit()
            readyAt = clock.systemUptime
        }
    }

    private final class Frames: NSObject, SCStreamOutput, @unchecked Sendable {
        private let lock = NSLock()
        private let context = CIContext(options: [.cacheIntermediates: false])
        private var current: (time: TimeInterval, image: CGImage)?

        func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
            guard type == .screen,
                  let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]],
                  let status = attachments.first?[.status] as? Int,
                  status == SCFrameStatus.complete.rawValue,
                  let pixels = CMSampleBufferGetImageBuffer(buffer) else { return }
            // ScreenCaptureKit sample presentation timestamps use the host clock.
            let time = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
            let image = CIImage(cvPixelBuffer: pixels)
            guard let rendered = context.createCGImage(image, from: image.extent) else { return }
            lock.withLock { current = (time, rendered) }
        }

        func latest(after time: TimeInterval) -> CGImage? {
            lock.withLock {
                guard let current, current.time >= time else { return nil }
                return current.image
            }
        }
    }

    static func run(iterations: Int, fps: Int) async throws {
        guard CGPreflightScreenCaptureAccess() else { throw BenchmarkError.missingPermission }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let fixture = Fixture()
        defer { fixture.window.close() }
        try await Task.sleep(for: .milliseconds(300))

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == CGWindowID(fixture.window.windowNumber) }) else {
            throw BenchmarkError.missingWindow
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        config.width = 640
        config.height = Int((640 * window.frame.height / window.frame.width).rounded())
        config.captureResolution = .nominal
        config.showsCursor = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        config.queueDepth = 3

        let frames = Frames()
        let stream = SCStream(filter: filter, configuration: config, delegate: nil)
        try stream.addStreamOutput(frames, type: .screen, sampleHandlerQueue: DispatchQueue(label: "FreeJumpEval.visualLatency"))
        let privacy = ScreenPrivacyFilter()
        let clock = ProcessInfo.processInfo
        // Warm the screenshot path and OCR once before collecting observations.
        let warm = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard privacy.filter(cgImage: warm, mode: .strict, useCache: false).redactedRegionCount > 0 else {
            throw BenchmarkError.redactionFailed
        }

        var samples: [Sample] = []
        for pair in 0..<iterations {
            for useStream in (pair.isMultiple(of: 2) ? [false, true] : [true, false]) {
                if useStream { try await stream.startCapture() }
                do {
                    // Both paths start after the same delay. The benchmark measures a warm stream.
                    try await Task.sleep(for: .milliseconds(300 + ((pair * 71) % 251)))
                    let start = clock.systemUptime
                    let host = CMClockGetTime(CMClockGetHostTimeClock()).seconds
                    fixture.click()
                    let deadline = start + 2
                    var matched: CGImage?
                    repeat {
                        let frame: CGImage?
                        if useStream {
                            frame = frames.latest(after: host)
                        } else {
                            frame = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                        }
                        if let frame, matches(frame, blue: fixture.alternate) {
                            matched = frame
                            break
                        }
                        try await Task.sleep(for: .milliseconds(4))
                    } while clock.systemUptime < deadline
                    guard let matched else { throw BenchmarkError.noMatchingFrame }
                    let captured = clock.systemUptime
                    guard let filtered = privacy.filteredJPEG(
                        cgImage: matched, mode: .strict, quality: 0.60, useCache: false
                    ), filtered.redactedRegionCount > 0 else {
                        throw BenchmarkError.redactionFailed
                    }
                    let finish = clock.systemUptime
                    samples.append(Sample(mode: useStream ? "stream" : "snapshot",
                                          clickToUIReadyMs: (fixture.readyAt - start) * 1000,
                                          uiReadyToCaptureMs: (captured - fixture.readyAt) * 1000,
                                          privacyAndEncodeMs: (finish - captured) * 1000,
                                          clickToFilteredFrameMs: (finish - start) * 1000))
                } catch {
                    if useStream { try? await stream.stopCapture() }
                    throw error
                }
                if useStream { try await stream.stopCapture() }
            }
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let report = Report(
            fps: fps, pairs: iterations,
            snapshot: Timing(samples.filter { $0.mode == "snapshot" }.map(\.clickToFilteredFrameMs)),
            stream: Timing(samples.filter { $0.mode == "stream" }.map(\.clickToFilteredFrameMs)),
            samples: samples
        )
        print(String(decoding: try encoder.encode(report), as: UTF8.self))
    }

    private static func matches(_ image: CGImage, blue: Bool) -> Bool {
        guard let center = image.cropping(to: CGRect(x: image.width / 2, y: image.height / 2, width: 1, height: 1)) else {
            return false
        }
        var pixel = [UInt8](repeating: 0, count: 4)
        return pixel.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                          bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                return false
            }
            context.draw(center, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return blue ? bytes[2] > 170 && bytes[0] < 80
                        : bytes[0] > 170 && bytes[2] < 80
        }
    }

}
