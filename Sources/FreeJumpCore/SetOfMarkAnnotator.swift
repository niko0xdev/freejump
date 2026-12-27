import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Draws crisp Set-of-Mark (`#N`) labels and subtle bounding hairlines AFTER downscaling
/// to fit within 1920×1080 (aspect preserved, never upscaled), matching AutoCua's magenta
/// with black rim contrast styling. Encodes high-clarity JPEG at quality 0.85.
public enum SetOfMarkAnnotator {
    public static let maxLongEdge = 1920
    public static let maxShortEdge = 1080
    public static let defaultJPEGQuality: CGFloat = 0.85

    /// Computes scale factor fitting `(width, height)` inside 1920×1080 without upscaling.
    public static func fitScale(width: Int, height: Int) -> Double {
        let w = max(1, width)
        let h = max(1, height)
        let longSide = Double(max(w, h))
        let shortSide = Double(min(w, h))
        return min(
            1.0,
            Double(maxLongEdge) / longSide,
            Double(maxShortEdge) / shortSide
        )
    }

    /// Downscales `cgImage` if it exceeds 1920×1080 (never upscales).
    public static func downscaleTo1080pIfNeeded(_ cgImage: CGImage) -> CGImage {
        let scale = fitScale(width: cgImage.width, height: cgImage.height)
        guard scale < 0.999 else { return cgImage }
        let outW = max(1, Int((Double(cgImage.width) * scale).rounded()))
        let outH = max(1, Int((Double(cgImage.height) * scale).rounded()))
        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return cgImage
        }
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: outW, height: outH))
        return ctx.makeImage() ?? cgImage
    }

    /// Annotates visible elements onto a 1080p-bounded copy of `cgImage`.
    /// Labels are drawn AFTER resizing so thin digits stay sharp at native delivered pixels.
    public static func annotate(
        cgImage: CGImage,
        elements: [ActionableElement],
        mapping: ScreenMapping,
        maxAnnotated: Int = 120
    ) -> CGImage {
        let base = downscaleTo1080pIfNeeded(cgImage)
        guard !elements.isEmpty, maxAnnotated > 0 else { return base }

        let width = base.width
        let height = base.height
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return base
        }

        // Draw original image in CG coordinates (origin bottom-left).
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: width, height: height))

        let scaleX = Double(width) / max(1.0, mapping.displayWidthPt)
        let scaleY = Double(height) / max(1.0, mapping.displayHeightPt)
        let magenta = CGColor(red: 1.0, green: 0.0, blue: 1.0, alpha: 0.92)
        let magentaBox = CGColor(red: 1.0, green: 0.0, blue: 1.0, alpha: 0.45)
        let blackRim = CGColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.95)
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 13.0, nil)

        var drawn = 0
        for el in elements {
            if drawn >= maxAnnotated { break }
            let leftPt = (el.centerX - el.width / 2.0) - mapping.displayOriginX
            let topPt = (el.centerY - el.height / 2.0) - mapping.displayOriginY
            let xPx = leftPt * scaleX
            let yTopPx = topPt * scaleY
            let wPx = el.width * scaleX
            let hPx = el.height * scaleY

            // Skip elements completely outside the image frame.
            if xPx + wPx < 0 || yTopPx + hPx < 0 || xPx > Double(width) || yTopPx > Double(height) {
                continue
            }

            // Flip Y into CoreGraphics bottom-left coordinate system.
            let rectY = Double(height) - yTopPx - hPx
            let rect = CGRect(x: xPx, y: rectY, width: max(1, wPx), height: max(1, hPx))

            ctx.saveGState()
            ctx.setStrokeColor(magentaBox)
            ctx.setLineWidth(1.0)
            ctx.stroke(rect)

            let labelText = "\(el.id)"
            let attrString = NSAttributedString(
                string: labelText,
                attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): magenta,
                    NSAttributedString.Key(kCTStrokeColorAttributeName as String): blackRim,
                    NSAttributedString.Key(kCTStrokeWidthAttributeName as String): -4.0
                ]
            )
            let line = CTLineCreateWithAttributedString(attrString)
            let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            let labelX = max(2.0, min(Double(width) - Double(bounds.width) - 4.0, rect.minX + 1.0))
            let labelY = max(2.0, min(Double(height) - Double(bounds.height) - 2.0, rect.maxY - Double(bounds.height) - 1.0))

            // Stroke black rim pass first, then crisp magenta fill pass on top.
            ctx.textPosition = CGPoint(x: labelX, y: labelY)
            ctx.setLineWidth(2.0)
            ctx.setStrokeColor(blackRim)
            ctx.setTextDrawingMode(.stroke)
            let strokeAttr = NSAttributedString(
                string: labelText,
                attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): blackRim
                ]
            )
            CTLineDraw(CTLineCreateWithAttributedString(strokeAttr), ctx)

            ctx.textPosition = CGPoint(x: labelX, y: labelY)
            ctx.setTextDrawingMode(.fill)
            let fillAttr = NSAttributedString(
                string: labelText,
                attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): magenta
                ]
            )
            CTLineDraw(CTLineCreateWithAttributedString(fillAttr), ctx)
            ctx.restoreGState()
            drawn += 1
        }

        return ctx.makeImage() ?? base
    }

    /// Encodes `cgImage` to high-clarity JPEG via ImageIO (`UTType.jpeg`) at default quality `0.85`.
    public static func encodeHighClarityJPEG(
        cgImage: CGImage,
        quality: CGFloat = defaultJPEGQuality
    ) -> Data? {
        let clamped = max(0.3, min(1.0, quality))
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            data as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: clamped
        ]
        CGImageDestinationAddImage(dest, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            return nil
        }
        return data as Data
    }
}
