import AppKit
import Foundation
import WebKit

/// Renders the official FreeJump **Glide** brand SVGs (`Resources/Brand/*.svg`)
/// into the macOS HIG `.iconset` resolutions (matching Figma `32:581`: `#3B3B42`
/// → `#1A1A1F` squircle + white Glide glyph rotated `+16°`) and optionally exports
/// bundled transparent PNG assets for `FreeJumpApp` and `docs/assets/`.
final class SVGRasterizer: NSObject, WKNavigationDelegate {
    private var webView: WKWebView!
    private var finished = false
    private var loadError: Error?

    func render(html: String, width: Int, height: Int) throws -> NSBitmapImageRep {
        let config = WKWebViewConfiguration()
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: height), configuration: config)
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")

        finished = false
        loadError = nil
        webView.loadHTMLString(html, baseURL: nil)

        let loadDeadline = Date().addingTimeInterval(10.0)
        while !finished && Date() < loadDeadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        if let loadError { throw loadError }
        guard finished else {
            throw NSError(domain: "SVGRasterizer", code: 1, userInfo: [NSLocalizedDescriptionKey: "Timed out loading SVG HTML"])
        }

        // Allow one layout/paint cycle.
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.06))

        let snapConfig = WKSnapshotConfiguration()
        snapConfig.rect = CGRect(x: 0, y: 0, width: width, height: height)
        snapConfig.snapshotWidth = NSNumber(value: width)
        snapConfig.afterScreenUpdates = true

        var snapshotImage: NSImage?
        var snapError: Error?
        var snapDone = false
        webView.takeSnapshot(with: snapConfig) { image, error in
            snapshotImage = image
            snapError = error
            snapDone = true
        }

        let snapDeadline = Date().addingTimeInterval(10.0)
        while !snapDone && Date() < snapDeadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        if let snapError { throw snapError }
        guard let image = snapshotImage,
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw NSError(domain: "SVGRasterizer", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to snapshot SVG"])
        }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        rep.size = NSSize(width: width, height: height)
        return rep
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finished = true
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loadError = error
        finished = true
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loadError = error
        finished = true
    }
}

func makeSVGHTML(svgContent: String, size: Int, rotateDegrees: Double = 0, contentScale: Double = 1.0, paddingPx: Double = 0) -> String {
    let innerSize = Double(size) - paddingPx * 2
    return """
    <!doctype html>
    <html>
    <head>
    <meta charset="utf-8">
    <style>
      html, body {
        margin: 0;
        padding: 0;
        width: \(size)px;
        height: \(size)px;
        background: transparent;
        overflow: hidden;
        display: flex;
        align-items: center;
        justify-content: center;
      }
      .wrap {
        width: \(innerSize)px;
        height: \(innerSize)px;
        display: flex;
        align-items: center;
        justify-content: center;
        transform: scale(\(contentScale)) rotate(\(rotateDegrees)deg);
        transform-origin: center center;
      }
      svg {
        width: 100% !important;
        height: 100% !important;
        display: block;
      }
    </style>
    </head>
    <body><div class="wrap">\(svgContent)</div></body>
    </html>
    """
}

func writePNG(_ rep: NSBitmapImageRep, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw CocoaError(.fileWriteUnknown)
    }
    try data.write(to: url)
}

func renderAppIcon(rep: NSBitmapImageRep, side: Int, glyphRep: NSBitmapImageRep) throws {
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

    // macOS HIG squircle canvas (824×824 centered inside 1024×1024, corner radius 186)
    let panelRect = NSRect(x: 100, y: 100, width: 824, height: 824)
    let cornerRadius: CGFloat = 186
    let panel = NSBezierPath(roundedRect: panelRect, xRadius: cornerRadius, yRadius: cornerRadius)

    // Soft outer macOS drop shadow
    cg.saveGState()
    cg.setShadow(
        offset: CGSize(width: 0, height: -18),
        blur: 30,
        color: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.28).cgColor
    )
    NSColor(srgbRed: 0x1A / 255.0, green: 0x1A / 255.0, blue: 0x1F / 255.0, alpha: 1.0).setFill()
    panel.fill()
    cg.restoreGState()

    // Figma 32:581 gradient: #3B3B42 (top) -> #1A1A1F (bottom)
    cg.saveGState()
    panel.addClip()
    let gradient = NSGradient(
        starting: NSColor(srgbRed: 0x3B / 255.0, green: 0x3B / 255.0, blue: 0x42 / 255.0, alpha: 1.0),
        ending: NSColor(srgbRed: 0x1A / 255.0, green: 0x1A / 255.0, blue: 0x1F / 255.0, alpha: 1.0)
    )!
    gradient.draw(in: panelRect, angle: 270)

    // Subtle inner top specular hairline
    let innerHighlight = NSBezierPath(
        roundedRect: panelRect.insetBy(dx: 3, dy: 3),
        xRadius: cornerRadius - 3,
        yRadius: cornerRadius - 3
    )
    innerHighlight.lineWidth = 4
    NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.11).setStroke()
    innerHighlight.stroke()

    // Draw rasterized Glide glyph (already rotated +16deg clockwise) centered inside squircle
    let glyphSide: CGFloat = 808
    let glyphRect = NSRect(
        x: panelRect.midX - glyphSide / 2,
        y: panelRect.midY - glyphSide / 2,
        width: glyphSide,
        height: glyphSide
    )
    if let cgGlyph = glyphRep.cgImage {
        cg.saveGState()
        if side >= 64 {
            cg.setShadow(
                offset: CGSize(width: 0, height: -10),
                blur: 18,
                color: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.22).cgColor
            )
        }
        cg.draw(cgGlyph, in: glyphRect)
        cg.restoreGState()
    }

    cg.restoreGState()

    // Subtle outer hairline border
    let borderPath = NSBezierPath(
        roundedRect: panelRect.insetBy(dx: 1, dy: 1),
        xRadius: cornerRadius - 1,
        yRadius: cornerRadius - 1
    )
    borderPath.lineWidth = 2.5
    NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.08).setStroke()
    borderPath.stroke()

    NSGraphicsContext.restoreGraphicsState()
}

func makeBitmap(side: Int) -> NSBitmapImageRep {
    NSBitmapImageRep(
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
}

// Entrypoint
let args = Array(CommandLine.arguments.dropFirst())
guard !args.isEmpty else {
    fputs("Usage: swift scripts/render-icon.swift OUTPUT_ICONSET_DIR [--export-assets]\n", stderr)
    exit(2)
}

let outputIconset = URL(fileURLWithPath: args[0], isDirectory: true)
let exportAssets = args.contains("--export-assets")

let scriptURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
let repoRoot = scriptURL.deletingLastPathComponent().deletingLastPathComponent()
let brandDir = repoRoot.appendingPathComponent("Resources/Brand")
let appResDir = repoRoot.appendingPathComponent("Sources/FreeJumpApp/Resources")
let docsAssetsDir = repoRoot.appendingPathComponent("docs/assets")

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)

let rasterizer = SVGRasterizer()

let glideSVG = try String(contentsOf: brandDir.appendingPathComponent("glide-glyph.svg"), encoding: .utf8)
let glyphRep = try rasterizer.render(
    html: makeSVGHTML(svgContent: glideSVG, size: 1024, rotateDegrees: 16, contentScale: 0.80),
    width: 1024,
    height: 1024
)

try FileManager.default.createDirectory(at: outputIconset, withIntermediateDirectories: true)
for nominal in [16, 32, 128, 256, 512] {
    for density in [1, 2] {
        let side = nominal * density
        let rep = makeBitmap(side: side)
        try renderAppIcon(rep: rep, side: side, glyphRep: glyphRep)
        let suffix = density == 1 ? "" : "@2x"
        let fn = "icon_\(nominal)x\(nominal)\(suffix).png"
        try writePNG(rep, to: outputIconset.appendingPathComponent(fn))
    }
}
print("Rendered macOS .iconset into \(outputIconset.path)")

if exportAssets {
    // App icon PNGs (squircle)
    let icon256 = makeBitmap(side: 256)
    try renderAppIcon(rep: icon256, side: 256, glyphRep: glyphRep)
    try writePNG(icon256, to: appResDir.appendingPathComponent("freejump-icon.png"))

    let icon512 = makeBitmap(side: 512)
    try renderAppIcon(rep: icon512, side: 512, glyphRep: glyphRep)
    try writePNG(icon512, to: docsAssetsDir.appendingPathComponent("freejump-icon.png"))

    // Menu bar template silhouette (36×36 @2x -> 18×18 pt)
    let menuSVG = try String(contentsOf: brandDir.appendingPathComponent("menubar-glyph.svg"), encoding: .utf8)
    let menuRep = try rasterizer.render(
        html: makeSVGHTML(svgContent: menuSVG, size: 36, rotateDegrees: 0, contentScale: 0.94),
        width: 36,
        height: 36
    )
    try writePNG(menuRep, to: appResDir.appendingPathComponent("menubar-glide.png"))

    // 4 official Glide mascot poses (360×360 @2x from 180×180 viewBox)
    for pose in ["ready", "working", "waiting", "done"] {
        let svg = try String(contentsOf: brandDir.appendingPathComponent("mascot-\(pose).svg"), encoding: .utf8)
        let rep = try rasterizer.render(
            html: makeSVGHTML(svgContent: svg, size: 360, rotateDegrees: 0, contentScale: 1.0),
            width: 360,
            height: 360
        )
        try writePNG(rep, to: appResDir.appendingPathComponent("mascot-\(pose).png"))
        try writePNG(rep, to: docsAssetsDir.appendingPathComponent("mascot-\(pose).png"))
    }
    print("Exported Glide PNG assets into \(appResDir.path) and \(docsAssetsDir.path)")
}
