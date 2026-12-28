import CoreGraphics
import Foundation
import Vision

public enum ScreenPrivacyMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case off
    case sensitivePatterns = "sensitive_patterns"
    case strict

    public var id: Self { self }

    public var displayName: String {
        switch self {
        case .off: return "Off"
        case .sensitivePatterns: return "Sensitive patterns"
        case .strict: return "Strict"
        }
    }
}

public protocol ScreenPrivacyPreferences: AnyObject, Sendable {
    var mode: ScreenPrivacyMode { get set }
}

public final class UserDefaultsScreenPrivacyPreferences: ScreenPrivacyPreferences, @unchecked Sendable {
    public static let shared = UserDefaultsScreenPrivacyPreferences()
    public static let storageKey = "freejump.screenPrivacyMode"

    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var mode: ScreenPrivacyMode {
        get {
            lock.lock()
            defer { lock.unlock() }
            guard let raw = defaults.string(forKey: Self.storageKey),
                  let parsed = ScreenPrivacyMode(rawValue: raw) else {
                return .sensitivePatterns
            }
            return parsed
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            defaults.set(newValue.rawValue, forKey: Self.storageKey)
        }
    }
}

public struct ScreenPrivacyFilterResult: Sendable {
    public let image: CGImage
    public let redactedRegionCount: Int
    public let cacheHit: Bool
    public let elapsedMs: Double
}

/// On-device Vision OCR privacy filter that hides emails, phone numbers, card-like digits,
/// IBAN-like strings, JWTs, and secret-shaped tokens in screenshots before they leave the Mac.
/// - Never logs or stores any recognised OCR text.
/// - Uses bottom-left Vision bounding boxes directly in CGContext pixel space (no vertical flip).
/// - Caches detected normalised rects by a fast sampled frame fingerprint to skip repeated OCR.
public final class ScreenPrivacyFilter: @unchecked Sendable {
    public static let shared = ScreenPrivacyFilter()

    private struct CacheEntry {
        let fingerprint: UInt64
        let mode: ScreenPrivacyMode
        let targetRectNorm: CGRect?
        let redactedNormRects: [CGRect]
    }

    private let lock = NSLock()
    private var lastCache: CacheEntry?

    private static let patternRegexes: [NSRegularExpression] = {
        let patterns = [
            #"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b"#, // email
            #"(?<!\w)(?:\+\d{1,3}[\s.-]?)?(?:\(?\d{2,4}\)?[\s.-]){2,3}\d{3,4}(?!\w)"#, // phone
            #"\b(?:\d[ -]?){13,19}\b"#, // card digits
            #"\b[A-Z]{2}\d{2}[A-Z0-9]{11,30}\b"#, // IBAN-like
            #"\beyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b"#, // JWT
            #"\b(?:sk-|sk_|ghp_|gho_|ghu_|ghs_|ghr_|xoxb-|xoxp-|xoxa-|AKIA)[A-Za-z0-9_-]{8,}\b"#, // API keys
            #"\b[a-fA-F0-9]{32,}\b"# // long hex secrets
        ]
        return patterns.compactMap { try? NSRegularExpression(pattern: $0) }
    }()

    public init() {}

    public static func containsSensitivePattern(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let nsRange = NSRange(trimmed.startIndex..., in: trimmed)
        for regex in patternRegexes {
            if regex.firstMatch(in: trimmed, range: nsRange) != nil {
                return true
            }
        }
        return false
    }

    /// The final capture pipeline shared by live screenshots and the visual latency benchmark.
    public func filteredJPEG(
        cgImage: CGImage,
        mode: ScreenPrivacyMode,
        quality: CGFloat,
        useCache: Bool = true
    ) -> (data: Data, width: Int, height: Int, redactedRegionCount: Int)? {
        let redacted = filter(cgImage: cgImage, mode: mode, useCache: useCache)
        let image = SetOfMarkAnnotator.downscaleTo1080pIfNeeded(redacted.image)
        guard let data = SetOfMarkAnnotator.encodeHighClarityJPEG(cgImage: image, quality: quality) else { return nil }
        return (data, image.width, image.height, redacted.redactedRegionCount)
    }

    /// Filters `cgImage` in memory according to `mode`.
    /// `targetWindowRectNorm` uses Vision bottom-left normalised coordinates `[0, 1]`.
    public func filter(
        cgImage: CGImage,
        mode: ScreenPrivacyMode,
        targetWindowRectNorm: CGRect? = nil,
        activeSecret: String = "",
        useCache: Bool = true
    ) -> ScreenPrivacyFilterResult {
        let t0 = CFAbsoluteTimeGetCurrent()
        guard mode != .off else {
            return ScreenPrivacyFilterResult(
                image: cgImage,
                redactedRegionCount: 0,
                cacheHit: false,
                elapsedMs: (CFAbsoluteTimeGetCurrent() - t0) * 1000
            )
        }

        let fingerprint = Self.computeFastFingerprint(cgImage)
        if useCache {
            lock.lock()
            let hit = lastCache.flatMap { entry -> [CGRect]? in
                guard entry.fingerprint == fingerprint,
                      entry.mode == mode,
                      entry.targetRectNorm == targetWindowRectNorm else {
                    return nil
                }
                return entry.redactedNormRects
            }
            lock.unlock()
            if let hit {
                let output = hit.isEmpty ? cgImage : Self.applyRedactionBoxes(to: cgImage, normRects: hit)
                return ScreenPrivacyFilterResult(
                    image: output,
                    redactedRegionCount: hit.count,
                    cacheHit: true,
                    elapsedMs: (CFAbsoluteTimeGetCurrent() - t0) * 1000
                )
            }
        }

        let ocrImage = Self.downscaleForOCRIfNeeded(cgImage, maxWidth: 1280)
        let normRects = Self.detectSensitiveNormRects(
            in: ocrImage,
            mode: mode,
            targetWindowRectNorm: targetWindowRectNorm,
            activeSecret: activeSecret
        )

        if useCache {
            lock.lock()
            lastCache = CacheEntry(
                fingerprint: fingerprint,
                mode: mode,
                targetRectNorm: targetWindowRectNorm,
                redactedNormRects: normRects
            )
            lock.unlock()
        }

        let output = normRects.isEmpty ? cgImage : Self.applyRedactionBoxes(to: cgImage, normRects: normRects)
        return ScreenPrivacyFilterResult(
            image: output,
            redactedRegionCount: normRects.count,
            cacheHit: false,
            elapsedMs: (CFAbsoluteTimeGetCurrent() - t0) * 1000
        )
    }

    public func clearCache() {
        lock.lock()
        lastCache = nil
        lock.unlock()
    }

    private static func detectSensitiveNormRects(
        in cgImage: CGImage,
        mode: ScreenPrivacyMode,
        targetWindowRectNorm: CGRect?,
        activeSecret: String
    ) -> [CGRect] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }

        guard let observations = request.results, !observations.isEmpty else {
            return []
        }

        var rects: [CGRect] = []
        for observation in observations {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let box = observation.boundingBox // normalised [0,1], bottom-left origin
            let outsideTarget: Bool
            if mode == .strict, let target = targetWindowRectNorm {
                outsideTarget = !target.intersects(box)
            } else {
                outsideTarget = false
            }

            let text = candidate.string
            let hasActiveSecret = !activeSecret.isEmpty && text.contains(activeSecret)
            let isSensitive = hasActiveSecret || containsSensitivePattern(text)
            if outsideTarget || isSensitive {
                rects.append(box)
                continue
            }

            // Re-check per-line text stripped of whitespace gaps for card/IBAN/phone runs.
            let compact = text.replacingOccurrences(of: " ", with: "")
            if containsSensitivePattern(compact) {
                rects.append(box)
            }
        }
        return rects
    }

    private static func applyRedactionBoxes(to cgImage: CGImage, normRects: [CGRect]) -> CGImage {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return cgImage }

        let colorSpace = cgImage.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return cgImage
        }

        let fullRect = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.draw(cgImage, in: fullRect)

        // Opaque privacy mask matching FreeJump's dark aesthetic; prevents recovery of text.
        ctx.setFillColor(CGColor(red: 0x16 / 255.0, green: 0x16 / 255.0, blue: 0x1A / 255.0, alpha: 1.0))
        ctx.setStrokeColor(CGColor(red: 0x7A / 255.0, green: 0x80 / 255.0, blue: 0x8E / 255.0, alpha: 0.6))
        ctx.setLineWidth(1.0)

        let padPx: CGFloat = 3
        for norm in normRects {
            // Vision boundingBox is normalised bottom-left, matching CGContext directly (no flip).
            let r = CGRect(
                x: norm.minX * CGFloat(width) - padPx,
                y: norm.minY * CGFloat(height) - padPx,
                width: norm.width * CGFloat(width) + padPx * 2,
                height: norm.height * CGFloat(height) + padPx * 2
            ).intersection(fullRect)
            if !r.isNull && r.width >= 2 && r.height >= 2 {
                ctx.fill(r)
                ctx.stroke(r.insetBy(dx: 0.5, dy: 0.5))
            }
        }
        return ctx.makeImage() ?? cgImage
    }

    private static func downscaleForOCRIfNeeded(_ cgImage: CGImage, maxWidth: Int) -> CGImage {
        guard cgImage.width > maxWidth, maxWidth > 0 else { return cgImage }
        let ratio = CGFloat(maxWidth) / CGFloat(cgImage.width)
        let targetH = max(1, Int((CGFloat(cgImage.height) * ratio).rounded()))
        let colorSpace = cgImage.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: maxWidth,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return cgImage
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: maxWidth, height: targetH))
        return ctx.makeImage() ?? cgImage
    }

    private static func computeFastFingerprint(_ cgImage: CGImage) -> UInt64 {
        let gridSize = 16
        var pixels = [UInt8](repeating: 0, count: gridSize * gridSize * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: gridSize,
            height: gridSize,
            bitsPerComponent: 8,
            bytesPerRow: gridSize * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return UInt64(cgImage.width) &<< 32 | UInt64(cgImage.height)
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: gridSize, height: gridSize))

        // FNV-1a 64-bit hash over dimensions + downsampled pixels.
        var hash: UInt64 = 14695981039346656037
        let mixByte: (UInt8) -> Void = { b in
            hash ^= UInt64(b)
            hash &*= 1099511628211
        }
        for v in [cgImage.width, cgImage.height] {
            withUnsafeBytes(of: v.littleEndian) { raw in
                for b in raw { mixByte(b) }
            }
        }
        for b in pixels { mixByte(b) }
        return hash
    }
}
