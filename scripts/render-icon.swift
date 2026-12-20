import AppKit
import Foundation

/// Renders the official FreeJump macOS app icon across all required `.iconset`
/// resolutions. Elevates Figma `brand/FreeJump mark` (`4:86`, upward jump arc)
/// with the Astryx Stone palette (`#2D2D36` → `#16161C`, crisp `#F7F7FB` arc,
/// warm `#E0B45A` takeoff spark).
func draw(_ rep: NSBitmapImageRep, _ side: Int) throws {
    guard let context = NSGraphicsContext(bitmapImageRep: rep) else {
        throw CocoaError(.fileWriteUnknown)
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context

    let cg = context.cgContext
    cg.setAllowsAntialiasing(true)
    cg.setShouldAntialias(true)
    cg.interpolationQuality = .high

    let s = CGFloat(side) / 1024.0
    cg.scaleBy(x: s, y: s)

    // macOS HIG squircle canvas (824×824 centered inside 1024×1024)
    let panelRect = NSRect(x: 100, y: 100, width: 824, height: 824)
    let cornerRadius: CGFloat = 186
    let panel = NSBezierPath(roundedRect: panelRect, xRadius: cornerRadius, yRadius: cornerRadius)

    // Soft outer drop shadow
    cg.saveGState()
    cg.setShadow(
        offset: CGSize(width: 0, height: -18),
        blur: 30,
        color: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.28).cgColor
    )
    NSColor(srgbRed: 0.086, green: 0.086, blue: 0.110, alpha: 1.0).setFill()
    panel.fill()
    cg.restoreGState()

    // Base obsidian-stone vertical gradient clipped to squircle
    cg.saveGState()
    panel.addClip()

    let baseGradient = NSGradient(
        starting: NSColor(srgbRed: 0x2D / 255.0, green: 0x2D / 255.0, blue: 0x36 / 255.0, alpha: 1.0),
        ending: NSColor(srgbRed: 0x16 / 255.0, green: 0x16 / 255.0, blue: 0x1C / 255.0, alpha: 1.0)
    )!
    // AppKit gradient angle 90 = bottom -> top, 270 = top -> bottom
    baseGradient.draw(in: panelRect, angle: 270)

    // Subtle radial top sheen for optical depth
    let sheenColorSpace = CGColorSpaceCreateDeviceRGB()
    let sheenColors = [
        NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.10).cgColor,
        NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.0).cgColor
    ] as CFArray
    if let sheenGradient = CGGradient(colorsSpace: sheenColorSpace, colors: sheenColors, locations: [0.0, 1.0]) {
        cg.drawRadialGradient(
            sheenGradient,
            startCenter: CGPoint(x: 512, y: 840),
            startRadius: 0,
            endCenter: CGPoint(x: 512, y: 690),
            endRadius: 560,
            options: [.drawsAfterEndLocation]
        )
    }

    // Subtle warm amber ambient glow near takeoff point
    if side >= 32 {
        let amberColors = [
            NSColor(srgbRed: 0xE0 / 255.0, green: 0xB4 / 255.0, blue: 0x5A / 255.0, alpha: 0.22).cgColor,
            NSColor(srgbRed: 0xE0 / 255.0, green: 0xB4 / 255.0, blue: 0x5A / 255.0, alpha: 0.0).cgColor
        ] as CFArray
        if let amberGlow = CGGradient(colorsSpace: sheenColorSpace, colors: amberColors, locations: [0.0, 1.0]) {
            cg.drawRadialGradient(
                amberGlow,
                startCenter: CGPoint(x: 292, y: 312),
                startRadius: 0,
                endCenter: CGPoint(x: 292, y: 312),
                endRadius: 210,
                options: []
            )
        }
    }

    // Inner specular highlight at top edge
    let innerHighlight = NSBezierPath(
        roundedRect: panelRect.insetBy(dx: 3, dy: 3),
        xRadius: cornerRadius - 3,
        yRadius: cornerRadius - 3
    )
    innerHighlight.lineWidth = 4
    NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.10).setStroke()
    innerHighlight.stroke()

    cg.restoreGState()

    // Crisp outer hairline border
    let borderPath = NSBezierPath(
        roundedRect: panelRect.insetBy(dx: 1, dy: 1),
        xRadius: cornerRadius - 1,
        yRadius: cornerRadius - 1
    )
    borderPath.lineWidth = 2.5
    NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.09).setStroke()
    borderPath.stroke()

    // Upward Jump Arc + Arrowhead wings drawn into a single transparency layer
    // so there is zero internal seam/shadow crease where the shaft meets the tip.
    let arcColor = NSColor(srgbRed: 0xF7 / 255.0, green: 0xF7 / 255.0, blue: 0xFB / 255.0, alpha: 1.0)
    let strokeWidth: CGFloat = side <= 32 ? 88 : 74

    let arc = NSBezierPath()
    if side >= 32 {
        // Leave a deliberate crisp gap from the takeoff spark dot
        arc.move(to: NSPoint(x: 318, y: 422))
        arc.curve(
            to: NSPoint(x: 726, y: 668),
            controlPoint1: NSPoint(x: 374, y: 632),
            controlPoint2: NSPoint(x: 548, y: 690)
        )
    } else {
        arc.move(to: NSPoint(x: 292, y: 318))
        arc.curve(
            to: NSPoint(x: 726, y: 668),
            controlPoint1: NSPoint(x: 342, y: 612),
            controlPoint2: NSPoint(x: 544, y: 690)
        )
    }
    arc.lineWidth = strokeWidth
    arc.lineCapStyle = .round
    arc.lineJoinStyle = .round

    let arrowhead = NSBezierPath()
    arrowhead.move(to: NSPoint(x: 568, y: 740))
    arrowhead.line(to: NSPoint(x: 726, y: 668))
    arrowhead.line(to: NSPoint(x: 664, y: 504))
    arrowhead.lineWidth = strokeWidth
    arrowhead.lineCapStyle = .round
    arrowhead.lineJoinStyle = .round

    cg.saveGState()
    if side >= 64 {
        cg.setShadow(
            offset: CGSize(width: 0, height: -12),
            blur: 22,
            color: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.36).cgColor
        )
    }
    cg.beginTransparencyLayer(auxiliaryInfo: nil)
    arcColor.setStroke()
    arc.stroke()
    arrowhead.stroke()
    cg.endTransparencyLayer()
    cg.restoreGState()

    // Warm Astryx amber takeoff spark (distinct dot cleanly preceding the jump arc)
    if side >= 32 {
        let sparkCenter = NSPoint(x: 298, y: 298)
        let sparkRadius: CGFloat = 40
        let sparkPath = NSBezierPath(
            ovalIn: NSRect(
                x: sparkCenter.x - sparkRadius,
                y: sparkCenter.y - sparkRadius,
                width: sparkRadius * 2,
                height: sparkRadius * 2
            )
        )
        cg.saveGState()
        cg.setShadow(
            offset: .zero,
            blur: 28,
            color: NSColor(srgbRed: 0xE0 / 255.0, green: 0xB4 / 255.0, blue: 0x5A / 255.0, alpha: 0.62).cgColor
        )
        let sparkGradient = NSGradient(
            starting: NSColor(srgbRed: 0xF1 / 255.0, green: 0xCE / 255.0, blue: 0x7A / 255.0, alpha: 1.0),
            ending: NSColor(srgbRed: 0xD4 / 255.0, green: 0x9C / 255.0, blue: 0x3D / 255.0, alpha: 1.0)
        )!
        sparkGradient.draw(in: sparkPath, angle: 270)
        cg.restoreGState()
    }

    NSGraphicsContext.restoreGraphicsState()
}

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: swift scripts/render-icon.swift OUTPUT_ICONSET_DIR\n", stderr)
    exit(2)
}
let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

for nominal in [16, 32, 128, 256, 512] {
    for density in [1, 2] {
        let side = nominal * density
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: side,
            pixelsHigh: side,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        try draw(rep, side)
        let suffix = density == 1 ? "" : "@2x"
        let fn = "icon_\(nominal)x\(nominal)\(suffix).png"
        try rep.representation(using: .png, properties: [:])!
            .write(to: destination.appendingPathComponent(fn))
    }
}
