import AppKit
import Foundation

func draw(_ rep: NSBitmapImageRep, _ side: Int) throws {
    guard let context = NSGraphicsContext(bitmapImageRep: rep) else { throw CocoaError(.fileWriteUnknown) }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    let s = CGFloat(side) / 1024
    context.cgContext.scaleBy(x: s, y: s)
    let panel = NSBezierPath(roundedRect: NSRect(x: 78, y: 78, width: 868, height: 868), xRadius: 212, yRadius: 212)
    let gradient = NSGradient(starting: NSColor(srgbRed: 0.08, green: 0.27, blue: 0.26, alpha: 1),
                              ending: NSColor(srgbRed: 0.04, green: 0.13, blue: 0.16, alpha: 1))!
    gradient.draw(in: panel, angle: 52)
    let trail = NSBezierPath()
    trail.move(to: NSPoint(x: 241, y: 285))
    trail.line(to: NSPoint(x: 443, y: 487))
    trail.line(to: NSPoint(x: 550, y: 390))
    trail.line(to: NSPoint(x: 773, y: 699))
    trail.lineWidth = 57
    trail.lineCapStyle = .round
    trail.lineJoinStyle = .round
    NSColor(srgbRed: 0.42, green: 0.94, blue: 0.76, alpha: 1).setStroke()
    trail.stroke()
    let tip = NSBezierPath()
    tip.move(to: NSPoint(x: 598, y: 688))
    tip.line(to: NSPoint(x: 773, y: 699))
    tip.line(to: NSPoint(x: 790, y: 527))
    tip.lineWidth = 57
    tip.lineCapStyle = .round
    tip.lineJoinStyle = .round
    tip.stroke()
    NSGraphicsContext.restoreGraphicsState()
}
guard CommandLine.arguments.count == 2 else { exit(2) }
let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for nominal in [16, 32, 128, 256, 512] {
    for density in [1, 2] {
        let side = nominal * density
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0)!
        try draw(rep, side)
        let suffix = density == 1 ? "" : "@2x"
        let fn = "icon_\(nominal)x\(nominal)\(suffix).png"
        try rep.representation(using: .png, properties: [:])!.write(to: destination.appendingPathComponent(fn))
    }
}
