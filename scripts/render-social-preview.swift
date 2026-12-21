import AppKit
import Foundation
import WebKit

/// Renders the `1280×640` GitHub Social Preview / Open Graph banner for FreeJump
/// using local PNG assets in `docs/assets/` (100% offline & deterministic).
final class BannerRenderer: NSObject, WKNavigationDelegate {
    private var webView: WKWebView!
    private var finished = false
    private var loadError: Error?

    func render(html: String, width: Int, height: Int) throws -> NSBitmapImageRep {
        let config = WKWebViewConfiguration()
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: height), configuration: config)
        webView.navigationDelegate = self
        finished = false
        loadError = nil
        webView.loadHTMLString(html, baseURL: nil)

        let loadDeadline = Date().addingTimeInterval(10.0)
        while !finished && Date() < loadDeadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        if let loadError { throw loadError }
        guard finished else {
            throw NSError(domain: "BannerRenderer", code: 1, userInfo: [NSLocalizedDescriptionKey: "Timed out loading HTML"])
        }
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.08))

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
            throw NSError(domain: "BannerRenderer", code: 2, userInfo: [NSLocalizedDescriptionKey: "Snapshot failed"])
        }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        rep.size = NSSize(width: width, height: height)
        return rep
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished = true }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loadError = error; finished = true
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loadError = error; finished = true
    }
}

func dataURI(_ url: URL) throws -> String {
    let data = try Data(contentsOf: url)
    return "data:image/png;base64,\(data.base64EncodedString())"
}

let scriptURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
let repoRoot = scriptURL.deletingLastPathComponent().deletingLastPathComponent()
let assetsDir = repoRoot.appendingPathComponent("docs/assets")

let iconURI = try dataURI(assetsDir.appendingPathComponent("freejump-icon.png"))
let readyURI = try dataURI(assetsDir.appendingPathComponent("mascot-ready.png"))
let workingURI = try dataURI(assetsDir.appendingPathComponent("mascot-working.png"))
let waitingURI = try dataURI(assetsDir.appendingPathComponent("mascot-waiting.png"))
let doneURI = try dataURI(assetsDir.appendingPathComponent("mascot-done.png"))

let html = """
<!doctype html>
<html>
<head>
<meta charset="utf-8">
<style>
  * { box-sizing: border-box; margin: 0; padding: 0; }
  html, body {
    width: 1280px;
    height: 640px;
    overflow: hidden;
    font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", "SF Pro Text", "Inter", sans-serif;
    background: linear-gradient(135deg, #0B1120 0%, #0F172A 55%, #0D1424 100%);
    color: #F1F5F9;
  }
  .canvas {
    position: relative;
    width: 1280px;
    height: 640px;
    padding: 68px 76px;
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 56px;
  }
  .glow-amber {
    position: absolute;
    width: 560px;
    height: 560px;
    right: 40px;
    top: -80px;
    background: radial-gradient(circle, rgba(99, 102, 241, 0.22) 0%, rgba(99, 102, 241, 0) 68%);
    pointer-events: none;
  }
  .glow-cool {
    position: absolute;
    width: 560px;
    height: 560px;
    left: -120px;
    bottom: -140px;
    background: radial-gradient(circle, rgba(6, 182, 212, 0.16) 0%, rgba(6, 182, 212, 0) 68%);
    pointer-events: none;
  }
  .grid {
    position: absolute;
    inset: 0;
    background-image: radial-gradient(rgba(240, 240, 249, 0.08) 1px, transparent 1px);
    background-size: 28px 28px;
    mask-image: linear-gradient(to bottom, rgba(0,0,0,0.65), rgba(0,0,0,0.18));
    -webkit-mask-image: linear-gradient(to bottom, rgba(0,0,0,0.65), rgba(0,0,0,0.18));
    pointer-events: none;
  }
  .left {
    position: relative;
    z-index: 2;
    flex: 1;
    max-width: 600px;
    display: flex;
    flex-direction: column;
    gap: 26px;
  }
  .brand-row {
    display: flex;
    align-items: center;
    gap: 18px;
  }
  .app-icon {
    width: 82px;
    height: 82px;
    display: block;
    filter: drop-shadow(0 12px 24px rgba(0, 0, 0, 0.45));
  }
  .wordmark {
    font-size: 58px;
    font-weight: 700;
    letter-spacing: -0.03em;
    color: #F7F7FB;
    line-height: 1;
  }
  .version-pill {
    margin-top: 6px;
    display: inline-flex;
    align-items: center;
    gap: 6px;
    font-size: 13px;
    font-weight: 600;
    color: #818CF8;
    letter-spacing: 0.02em;
  }
  .tagline {
    font-size: 28px;
    font-weight: 500;
    line-height: 1.32;
    letter-spacing: -0.015em;
    color: #E5E5EE;
  }
  .subline {
    font-size: 17px;
    line-height: 1.5;
    color: #9D9DA8;
    max-width: 520px;
  }
  .chips {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
    margin-top: 6px;
  }
  .chip {
    font-size: 12.5px;
    font-weight: 500;
    color: #E5E5EE;
    background: rgba(240, 240, 249, 0.07);
    border: 1px solid rgba(240, 240, 249, 0.14);
    padding: 6px 12px;
    border-radius: 999px;
    white-space: nowrap;
  }
  .chip.accent {
    color: #22D3EE;
    border-color: rgba(6, 182, 212, 0.38);
    background: rgba(6, 182, 212, 0.11);
  }
  .right {
    position: relative;
    z-index: 2;
    width: 470px;
    display: flex;
    flex-direction: column;
    gap: 20px;
    align-items: center;
  }
  .pill {
    width: 430px;
    height: 48px;
    border-radius: 18px;
    background: rgba(15, 23, 42, 0.88);
    border: 1px solid rgba(148, 163, 184, 0.24);
    display: flex;
    align-items: center;
    padding: 0 10px 0 12px;
    gap: 10px;
    color: #F1F5F9;
  }
  .pill.idle {
    transform: translateX(-16px);
  }
  .pill.running {
    transform: translateX(16px);
    border-color: transparent;
    background:
      linear-gradient(rgba(15, 23, 42, 0.94), rgba(15, 23, 42, 0.94)) padding-box,
      linear-gradient(110deg, rgba(99, 102, 241, 0.95), rgba(6, 182, 212, 0.95), rgba(99, 102, 241, 0.25)) border-box;
    border-width: 1.5px;
  }
  .pill-x {
    width: 26px;
    height: 26px;
    display: flex;
    align-items: center;
    justify-content: center;
    color: #94A3B8;
    font-size: 13px;
    font-weight: 600;
  }
  .pill-placeholder {
    flex: 1;
    font-size: 15.5px;
    color: #94A3B8;
  }
  .pill-mic {
    width: 26px;
    height: 26px;
    border-radius: 999px;
    background: rgba(99, 102, 241, 0.16);
    border: 0.75px solid rgba(99, 102, 241, 0.35);
    display: flex;
    align-items: center;
    justify-content: center;
    color: #818CF8;
    font-size: 12px;
  }
  .pill-chevron {
    width: 26px;
    height: 26px;
    display: flex;
    align-items: center;
    justify-content: center;
    color: #94A3B8;
    font-size: 14px;
  }
  .pill-mascot {
    width: 30px;
    height: 30px;
    object-fit: contain;
  }
  .pill-mono {
    flex: 1;
    font-family: "SF Mono", "Geist Mono", Menlo, monospace;
    font-size: 13.5px;
    color: #E2E8F0;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .stop-ring {
    width: 30px;
    height: 30px;
    border-radius: 999px;
    border: 1px solid rgba(99, 102, 241, 0.55);
    display: flex;
    align-items: center;
    justify-content: center;
  }
  .stop-core {
    width: 22px;
    height: 22px;
    border-radius: 999px;
    background: #6366F1;
    display: flex;
    align-items: center;
    justify-content: center;
  }
  .stop-sq {
    width: 8px;
    height: 8px;
    border-radius: 2px;
    background: #FFFFFF;
  }
  .pill-label {
    font-size: 12px;
    font-weight: 600;
    color: rgba(240, 240, 249, 0.45);
    letter-spacing: 0.08em;
    text-transform: uppercase;
    margin-bottom: -10px;
  }
  .mascot-card {
    margin-top: 12px;
    width: 440px;
    padding: 18px 20px 14px;
    border-radius: 22px;
    background: rgba(255, 255, 255, 0.05);
    border: 1px solid rgba(240, 240, 249, 0.12);
    backdrop-filter: blur(16px);
    display: flex;
    justify-content: space-between;
    align-items: flex-end;
    gap: 10px;
  }
  .pose {
    flex: 1;
    display: flex;
    flex-direction: column;
    align-items: center;
    gap: 6px;
  }
  .pose img {
    width: 72px;
    height: 72px;
    object-fit: contain;
  }
  .pose span {
    font-size: 11.5px;
    font-weight: 600;
    color: #B8B8C4;
  }
</style>
</head>
<body>
  <div class="canvas">
    <div class="grid"></div>
    <div class="glow-amber"></div>
    <div class="glow-cool"></div>

    <div class="left">
      <div class="brand-row">
        <img class="app-icon" src="\(iconURI)" alt="FreeJump" />
        <div>
          <div class="wordmark">FreeJump</div>
          <div class="version-pill">v0.7.14 · macOS 14+ · Apple Silicon &amp; Intel</div>
        </div>
      </div>

      <div class="tagline">Open-source Skydive alternative<br/>for the AI agents already on your Mac.</div>
      <div class="subline">Autonomous Fast GUI, voice input, 25 safe MCP tools, and <strong>Glide</strong> the flying squirrel.</div>

      <div class="chips">
        <span class="chip">Fast GUI</span>
        <span class="chip">Claude Code</span>
        <span class="chip">Codex</span>
        <span class="chip">OpenCode</span>
        <span class="chip">Gemini CLI</span>
        <span class="chip">Pi</span>
        <span class="chip accent">Apple Notarized</span>
        <span class="chip">Apache-2.0</span>
      </div>
    </div>

    <div class="right">
      <div class="pill idle">
        <div class="pill-x">✕</div>
        <div class="pill-placeholder">Control computer</div>
        <div class="pill-mic">●</div>
        <div class="pill-chevron">⌄</div>
      </div>

      <div class="pill running">
        <img class="pill-mascot" src="\(workingURI)" alt="Glide Working" />
        <div class="pill-mono">Bash · swift test --parallel</div>
        <div class="stop-ring"><div class="stop-core"><div class="stop-sq"></div></div></div>
      </div>

      <div class="mascot-card">
        <div class="pose"><img src="\(readyURI)" alt="Ready" /><span>Ready</span></div>
        <div class="pose"><img src="\(workingURI)" alt="Working" /><span>Working</span></div>
        <div class="pose"><img src="\(waitingURI)" alt="Waiting" /><span>Waiting</span></div>
        <div class="pose"><img src="\(doneURI)" alt="Done" /><span>Done</span></div>
      </div>
    </div>
  </div>
</body>
</html>
"""

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)

let renderer = BannerRenderer()
let rep = try renderer.render(html: html, width: 1280, height: 640)
let outURL = assetsDir.appendingPathComponent("social-preview.png")
guard let png = rep.representation(using: .png, properties: [:]) else {
    throw CocoaError(.fileWriteUnknown)
}
try png.write(to: outURL)
print("Saved social preview (\(rep.pixelsWide)x\(rep.pixelsHigh)): \(outURL.path)")
