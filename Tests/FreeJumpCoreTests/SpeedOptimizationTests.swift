import CoreGraphics
import Foundation
import Testing
@testable import FreeJumpCore

@Suite("SpeedOptimization")
struct SpeedOptimizationTests {
    @Test("ProviderCapabilityCache persists fallbacks with 24h TTL per endpoint and model")
    func capabilityCachePersistenceAndTTL() {
        let suite = "io.github.niko0xdev.freejump.tests.capcache-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let cache = ProviderCapabilityCache(defaults: defaults)
        let t0: TimeInterval = 1_700_000_000
        let initial = cache.entry(baseURLString: "https://api.example.com/v1", model: "claude-sonnet-4", now: t0)
        #expect(!initial.thinkingDisableUnsupported)
        #expect(!initial.fastAnthropicOptionsUnsupported)
        #expect(!initial.fastTextModelUnsupported)

        cache.mark(
            baseURLString: "https://api.example.com/v1",
            model: "claude-sonnet-4",
            thinkingDisableUnsupported: true,
            fastTextModelUnsupported: true,
            now: t0
        )
        let hit = cache.entry(baseURLString: "https://api.example.com/v1", model: "claude-sonnet-4", now: t0 + 3600)
        #expect(hit.thinkingDisableUnsupported)
        #expect(!hit.fastAnthropicOptionsUnsupported)
        #expect(hit.fastTextModelUnsupported)

        // Different model is isolated
        let other = cache.entry(baseURLString: "https://api.example.com/v1", model: "other-model", now: t0 + 3600)
        #expect(!other.thinkingDisableUnsupported)

        // Expired after 24h TTL
        let expired = cache.entry(baseURLString: "https://api.example.com/v1", model: "claude-sonnet-4", now: t0 + ProviderCapabilityCache.ttlSeconds + 1)
        #expect(!expired.thinkingDisableUnsupported)
        #expect(!expired.fastTextModelUnsupported)
    }

    @Test("WebIntentPreFetcher matches live web queries and rejects app/multi-step/URL prompts")
    func webIntentPreFetcher() {
        #expect(WebIntentPreFetcher.extractLiveWebQuery(from: "check xem giá BTC bao nhiêu rồi") == "BTC price USD")
        #expect(WebIntentPreFetcher.extractLiveWebQuery(from: "What is the Bitcoin price today?") == "BTC price USD")
        #expect(WebIntentPreFetcher.extractLiveWebQuery(from: "giá vàng hôm nay") == "gold price today USD VND")
        #expect(WebIntentPreFetcher.extractLiveWebQuery(from: "thời tiết Hà Nội hôm nay") == "thời tiết Hà Nội")
        #expect(WebIntentPreFetcher.extractLiveWebQuery(from: "check thời tiết Đà Nẵng") == "thời tiết Đà Nẵng")
        #expect(WebIntentPreFetcher.extractLiveWebQuery(from: "weather in Tokyo today") == "weather in Tokyo")
        #expect(WebIntentPreFetcher.extractLiveWebQuery(from: "tra cứu tỷ giá USD VND") == "tỷ giá USD VND")

        // Reject app commands, compound prompts, URLs
        #expect(WebIntentPreFetcher.extractLiveWebQuery(from: "check slack xem có ai nhắn không") == nil)
        #expect(WebIntentPreFetcher.extractLiveWebQuery(from: "mở chrome và check giá BTC") == nil)
        #expect(WebIntentPreFetcher.extractLiveWebQuery(from: "tạo note giá BTC hôm nay") == nil)
        #expect(WebIntentPreFetcher.extractLiveWebQuery(from: "https://example.com thời tiết") == nil)
        #expect(WebIntentPreFetcher.extractLiveWebQuery(from: "open safari and search bitcoin price") == nil)
    }

    @Test("WindowOcclusionFilter fast-path skips non-intersecting windows above owner")
    func occlusionNonIntersectingFastPath() {
        let ownerFrame = CGRect(x: -1400, y: 40, width: 800, height: 600)
        let el = ActionableElement(
            id: 1,
            role: "AXButton",
            label: "Submit",
            centerX: -1000,
            centerY: 300,
            width: 120,
            height: 36
        )
        let stack: [WindowStackEntry] = [
            // Window on user's main display does NOT intersect virtual display window
            WindowStackEntry(pid: 999, windowID: 1, frame: CGRect(x: 100, y: 100, width: 900, height: 700)),
            WindowStackEntry(pid: 555, windowID: 2, frame: ownerFrame)
        ]
        let filtered = WindowOcclusionFilter.filter(
            elements: [el],
            owningWindowFrame: ownerFrame,
            owningPID: 555,
            windowStack: stack
        )
        #expect(filtered.count == 1)
        #expect(filtered[0].visibilityPercent == 100)
    }
}
