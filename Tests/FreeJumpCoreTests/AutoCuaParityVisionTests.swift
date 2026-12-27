import CoreGraphics
import Foundation
import Testing
@testable import FreeJumpCore

@Suite("AutoCuaParityVision")
struct AutoCuaParityVisionTests {
    @Test("20x20 occlusion filter drops fully hidden elements and computes partial percentages")
    func occlusionFilterGrid() {
        let full = CGRect(x: 100, y: 100, width: 100, height: 100)
        #expect(WindowOcclusionFilter.visibleFraction(of: full, occludedBy: []) == 1.0)
        #expect(WindowOcclusionFilter.visibleFraction(of: full, occludedBy: [full]) == 0.0)

        let halfCover = CGRect(x: 100, y: 100, width: 50, height: 100)
        let frac = WindowOcclusionFilter.visibleFraction(of: full, occludedBy: [halfCover])
        #expect(frac >= 0.45 && frac <= 0.55)

        let owner = WindowStackEntry(pid: 20, windowID: 2, frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let topWindow = WindowStackEntry(pid: 10, windowID: 1, frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        let hiddenBtn = ActionableElement(id: 1, role: "AXButton", label: "Hidden", centerX: 100, centerY: 100, width: 80, height: 30)
        let partialBtn = ActionableElement(id: 2, role: "AXButton", label: "Partial", centerX: 400, centerY: 100, width: 100, height: 40)
        let visibleBtn = ActionableElement(id: 3, role: "AXButton", label: "Visible", centerX: 600, centerY: 100, width: 80, height: 30)

        let filtered = WindowOcclusionFilter.filter(
            elements: [hiddenBtn, partialBtn, visibleBtn],
            owningWindowFrame: owner.frame,
            owningPID: 20,
            windowStack: [topWindow, owner]
        )
        #expect(filtered.count == 2)
        #expect(filtered.contains { $0.element.label == "Visible" && $0.visibilityPercent == 100 })
        #expect(filtered.contains { $0.element.label == "Partial" && $0.visibilityPercent < 100 && $0.visibilityPercent > 0 })
        let annotatedEl = ActionableElement(id: 2, role: "AXButton", label: "Partial", centerX: 400, centerY: 100, width: 100, height: 40, visibilityPercent: 48)
        #expect(annotatedEl.formattedPromptLine().contains("(partial 48%)"))
    }

    @Test("Vision OCR fusion deduplicates existing AX labels and redacts secrets")
    func ocrFusionDedupAndRedact() {
        let existing = [
            ActionableElement(id: 1, role: "AXButton", label: "Submit", centerX: 200, centerY: 100, width: 100, height: 32)
        ]
        let regions = [
            OCRDetectedRegion(text: "Submit", frameGlobal: CGRect(x: 155, y: 88, width: 90, height: 24), confidence: 0.95),
            OCRDetectedRegion(text: "Canvas Action", frameGlobal: CGRect(x: 400, y: 200, width: 120, height: 24), confidence: 0.9),
            OCRDetectedRegion(text: "sk-ant-api03-1234567890abcdefghijklmno", frameGlobal: CGRect(x: 400, y: 260, width: 220, height: 24), confidence: 0.9),
            OCRDetectedRegion(text: "LowConf", frameGlobal: CGRect(x: 400, y: 320, width: 80, height: 20), confidence: 0.2)
        ]
        let fused = VisionElementFusion.fuse(ocrRegions: regions, into: existing)
        #expect(fused.count == 3)
        #expect(fused[1].role == "AXOCRText")
        #expect(fused[1].id == 2)
        #expect(fused[1].label == "Canvas Action")
        #expect(!fused[2].label.contains("1234567890abcdefghijklmno"))
    }

    @Test("SetOfMarkAnnotator fits 1080p without upscaling and encodes valid JPEG")
    func setOfMarkDownscaleAndEncode() throws {
        #expect(SetOfMarkAnnotator.fitScale(width: 2940, height: 1912) < 1.0)
        #expect(SetOfMarkAnnotator.fitScale(width: 1280, height: 720) == 1.0)

        let ctx = try #require(CGContext(
            data: nil,
            width: 320,
            height: 200,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 200))
        let img = try #require(ctx.makeImage())
        let mapping = ScreenMapping(shotWidth: 320, shotHeight: 200, displayOriginX: 0, displayOriginY: 0, displayWidthPt: 320, displayHeightPt: 200)
        let el = ActionableElement(id: 7, role: "AXButton", label: "OK", centerX: 160, centerY: 100, width: 60, height: 28)
        let annotated = SetOfMarkAnnotator.annotate(cgImage: img, elements: [el], mapping: mapping)
        #expect(annotated.width == 320 && annotated.height == 200)
        let jpeg = try #require(SetOfMarkAnnotator.encodeHighClarityJPEG(cgImage: annotated, quality: 0.85))
        #expect(jpeg.count > 200)
        #expect(jpeg[0] == 0xFF && jpeg[1] == 0xD8) // JPEG SOI header
    }

    @Test("FastGUICommand marks non-visual digest commands accurately")
    func skipScanClassification() {
        #expect(FastGUICommand.webSearch(query: "btc", maxResults: 5).isNonVisualDigestOnly == true)
        #expect(FastGUICommand.browserScrape(mode: "records", offset: 0, port: nil).isNonVisualDigestOnly == true)
        #expect(FastGUICommand.indexRead(id: 1).isNonVisualDigestOnly == true)
        #expect(FastGUICommand.recall(query: "slack", app: "Slack").isNonVisualDigestOnly == true)
        #expect(FastGUICommand.click(x: 10, y: 20, button: "left", clicks: 1).isNonVisualDigestOnly == false)
        #expect(FastGUICommand.look.isNonVisualDigestOnly == false)
    }
}
