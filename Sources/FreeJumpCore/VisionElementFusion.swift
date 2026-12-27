import CoreGraphics
import Foundation
import Vision

/// A text region detected via Apple Vision OCR for fusion into the actionable element table.
public struct OCRDetectedRegion: Equatable, Sendable {
    public let text: String
    public let frameGlobal: CGRect
    public let confidence: Float

    public init(text: String, frameGlobal: CGRect, confidence: Float) {
        self.text = text
        self.frameGlobal = frameGlobal
        self.confidence = confidence
    }
}

/// Runs on-device Apple Vision OCR (`VNRecognizeTextRequest`, accurate level, confidence >= 0.4)
/// on a 1x-scaled capture and fuses missing visible labels into `ActionableElement` lists
/// so canvas, Electron, and custom-drawn controls become addressable by `#N`.
public enum VisionElementFusion {
    public static let defaultMinConfidence: Float = 0.4
    public static let defaultMaxAdded = 40
    public static let maxOCRLongEdge = 1920

    /// Recognizes text regions in `cgImage` mapped to global logical points via `mapping`.
    public static func recognizeRegions(
        in cgImage: CGImage,
        mapping: ScreenMapping,
        minConfidence: Float = defaultMinConfidence
    ) -> [OCRDetectedRegion] {
        let ocrImage = downscaleIfNeeded(cgImage, maxLongEdge: maxOCRLongEdge)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.01

        let handler = VNImageRequestHandler(cgImage: ocrImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }

        guard let observations = request.results, !observations.isEmpty else {
            return []
        }

        var regions: [OCRDetectedRegion] = []
        regions.reserveCapacity(observations.count)
        for obs in observations {
            guard let candidate = obs.topCandidates(1).first,
                  candidate.confidence >= minConfidence else {
                continue
            }
            let text = ElementTextHygiene.clean(candidate.string, maxLength: 120)
            guard !text.isEmpty else { continue }
            // Vision bounding boxes are normalized with origin at bottom-left.
            let bb = obs.boundingBox
            let topLeftX = bb.minX * mapping.displayWidthPt + mapping.displayOriginX
            let topLeftY = (1.0 - bb.maxY) * mapping.displayHeightPt + mapping.displayOriginY
            let width = bb.width * mapping.displayWidthPt
            let height = bb.height * mapping.displayHeightPt
            guard width >= 6, height >= 6 else { continue }
            let globalRect = CGRect(x: topLeftX, y: topLeftY, width: width, height: height)
            regions.append(OCRDetectedRegion(text: text, frameGlobal: globalRect, confidence: candidate.confidence))
        }
        return regions
    }

    /// Merges OCR regions into `existing` Accessibility elements, deduplicating overlaps
    /// and redacting sensitive text patterns before appending as `AXOCRText`.
    public static func fuse(
        ocrRegions: [OCRDetectedRegion],
        into existing: [ActionableElement],
        maxAdded: Int = defaultMaxAdded
    ) -> [ActionableElement] {
        guard !ocrRegions.isEmpty, maxAdded > 0 else { return existing }

        let existingRects: [(rect: CGRect, normLabel: String, normValue: String)] = existing.map { el in
            let r = CGRect(
                x: el.centerX - el.width / 2.0,
                y: el.centerY - el.height / 2.0,
                width: el.width,
                height: el.height
            )
            return (
                rect: r,
                normLabel: ElementTextHygiene.clean(el.label).lowercased(),
                normValue: ElementTextHygiene.clean(el.value).lowercased()
            )
        }

        var nextID = (existing.map(\.id).max() ?? 0) + 1
        var result = existing
        var added = 0
        var acceptedRects: [(rect: CGRect, normText: String)] = []

        for region in ocrRegions {
            if added >= maxAdded { break }
            let cleaned = ElementTextHygiene.clean(region.text, maxLength: 100)
            guard !cleaned.isEmpty, region.confidence >= defaultMinConfidence else { continue }

            // Redact sensitive values before surfacing OCR text in prompts.
            let redacted = SecretRedactor.redactPatterns(cleaned)
            let normText = cleaned.lowercased()
            let center = CGPoint(x: region.frameGlobal.midX, y: region.frameGlobal.midY)

            // Skip if center sits inside an existing AX control or overlaps >= 50% with matching text.
            let duplicatesAX = existingRects.contains { item in
                if item.rect.contains(center) { return true }
                let ratio = overlapFraction(region.frameGlobal, item.rect)
                if ratio >= 0.5 && (item.normLabel == normText || item.normValue == normText) {
                    return true
                }
                return false
            }
            if duplicatesAX { continue }

            let duplicatesOCR = acceptedRects.contains { item in
                overlapFraction(region.frameGlobal, item.rect) >= 0.5 && item.normText == normText
            }
            if duplicatesOCR { continue }

            let el = ActionableElement(
                id: nextID,
                role: "AXOCRText",
                label: redacted,
                value: nil,
                centerX: Double(region.frameGlobal.midX),
                centerY: Double(region.frameGlobal.midY),
                width: Double(region.frameGlobal.width),
                height: Double(region.frameGlobal.height),
                enabled: true
            )
            result.append(el)
            acceptedRects.append((region.frameGlobal, normText))
            nextID += 1
            added += 1
        }
        return result
    }

    private static func overlapFraction(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let inter = a.intersection(b)
        guard !inter.isNull, inter.width > 0, inter.height > 0 else { return 0 }
        let area = min(a.width * a.height, b.width * b.height)
        guard area > 0 else { return 0 }
        return (inter.width * inter.height) / area
    }

    private static func downscaleIfNeeded(_ image: CGImage, maxLongEdge: Int) -> CGImage {
        let longEdge = max(image.width, image.height)
        guard longEdge > maxLongEdge, maxLongEdge > 0 else { return image }
        let scale = Double(maxLongEdge) / Double(longEdge)
        let newW = max(1, Int((Double(image.width) * scale).rounded()))
        let newH = max(1, Int((Double(image.height) * scale).rounded()))
        guard let ctx = CGContext(
            data: nil,
            width: newW,
            height: newH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: newW, height: newH))
        return ctx.makeImage() ?? image
    }
}
