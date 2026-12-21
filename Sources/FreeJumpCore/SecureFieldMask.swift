import CoreGraphics
import Foundation

/// Masks visible `AXSecureTextField` regions in captured screenshots before any image
/// leaves FreeJump.app, so password characters or dots never reach an LLM.
public enum SecureFieldMasker {
    /// Returns a copy of `cgImage` with every global `secureRectsGlobal` area mapped
    /// into screenshot pixel space and painted with an opaque dark redaction block.
    /// Returns the original image untouched when `secureRectsGlobal` is empty.
    public static func redact(
        cgImage: CGImage,
        secureRectsGlobal: [CGRect],
        mapping: ScreenMapping,
        paddingPx: CGFloat = 4
    ) -> CGImage {
        guard !secureRectsGlobal.isEmpty else { return cgImage }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0,
              mapping.shotWidth > 0, mapping.shotHeight > 0,
              mapping.displayWidthPt > 0, mapping.displayHeightPt > 0 else {
            return cgImage
        }

        let scaleX = CGFloat(width) / CGFloat(mapping.displayWidthPt)
        let scaleY = CGFloat(height) / CGFloat(mapping.displayHeightPt)

        var mappedRects: [CGRect] = []
        for rect in secureRectsGlobal {
            guard rect.width > 0, rect.height > 0 else { continue }
            let localX = rect.minX - CGFloat(mapping.displayOriginX)
            let localY = rect.minY - CGFloat(mapping.displayOriginY)
            // Quartz global origin is top-left; CGContext drawing origin is bottom-left.
            let pxX = localX * scaleX - paddingPx
            let pxW = rect.width * scaleX + paddingPx * 2
            let pxH = rect.height * scaleY + paddingPx * 2
            let pxYFromTop = localY * scaleY - paddingPx
            let cgY = CGFloat(height) - (pxYFromTop + pxH)
            let candidate = CGRect(x: pxX, y: cgY, width: pxW, height: pxH)
                .intersection(CGRect(x: 0, y: 0, width: width, height: height))
            if !candidate.isNull && candidate.width >= 2 && candidate.height >= 2 {
                mappedRects.append(candidate)
            }
        }
        guard !mappedRects.isEmpty else { return cgImage }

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

        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        let fillColor = CGColor(red: 0x16 / 255.0, green: 0x16 / 255.0, blue: 0x1A / 255.0, alpha: 1.0)
        let borderColor = CGColor(red: 0xE0 / 255.0, green: 0xB4 / 255.0, blue: 0x5A / 255.0, alpha: 0.9)

        for r in mappedRects {
            ctx.setFillColor(fillColor)
            ctx.fill(r)
            ctx.setStrokeColor(borderColor)
            ctx.setLineWidth(1.5)
            ctx.stroke(r.insetBy(dx: 0.75, dy: 0.75))
        }

        return ctx.makeImage() ?? cgImage
    }
}
