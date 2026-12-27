import Foundation
import Testing
@testable import FreeJumpCore

@Suite("WebSearchAndMobile")
struct WebSearchAndMobileTests {
    @Test("DuckDuckGo Lite parser unwraps redirect URLs and skips unsafe schemes")
    func ddgParser() {
        let html = #"""
        <table>
          <tr><td><a class="result-link" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fswift.org%2Fblog">Swift <b>Blog</b></a></td></tr>
          <tr><td class="result-snippet">Official &amp; latest news for Swift.</td></tr>
          <tr><td><a class="result-link" href="javascript:alert(1)">Bad</a></td></tr>
        </table>
        """#
        let items = LiveWebSearchDriver.parseDuckDuckGoLiteHTML(html, maxResults: 5)
        #expect(items.count == 1)
        #expect(items[0].title == "Swift Blog")
        #expect(items[0].url == "https://swift.org/blog")
        #expect(items[0].snippet == "Official & latest news for Swift.")

        let framed = LiveWebSearchDriver.formatUntrustedResults(query: "swift", items: items)
        #expect(framed.hasPrefix("<untrusted_web_result"))
        #expect(framed.hasSuffix("</untrusted_web_result>"))
    }

    @Test("DuckDuckGo Lite parser handles href-before-class and filters ad redirects")
    func ddgParserLiveAttributeOrderAndAds() {
        let html = #"""
        <table>
          <tr><td><a rel="nofollow" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fduckduckgo.com%2Fy.js%3Fad_domain%3Dexample.com" class='result-link'>Sponsored Ad</a></td></tr>
          <tr><td><a rel="nofollow" class="result-link" href="//duckduckgo.com/y.js?ad_domain=example.com">more info</a></td></tr>
          <tr><td class='result-snippet'>Ad copy ignored.</td></tr>
          <tr><td><a rel="nofollow" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fcoinmarketcap.com%2Fcurrencies%2Fbitcoin%2F&amp;rut=abc" class='result-link'>Bitcoin price today</a></td></tr>
          <tr><td class='result-snippet'>Live BTC price in USD.</td></tr>
        </table>
        """#
        let items = LiveWebSearchDriver.parseDuckDuckGoLiteHTML(html, maxResults: 5)
        #expect(items.count == 1)
        #expect(items[0].title == "Bitcoin price today")
        #expect(items[0].url == "https://coinmarketcap.com/currencies/bitcoin/")
    }

    @Test("MobileControlValidator rejects shell injection and validates Android UI XML")
    func mobileValidationAndXML() {
        #expect(MobileControlValidator.validateDeviceID("emulator-5554") == "emulator-5554")
        #expect(MobileControlValidator.validateDeviceID("bad;rm -rf /") == nil)
        #expect(MobileControlValidator.validateAppID("com.apple.Preferences") == "com.apple.Preferences")
        #expect(MobileControlValidator.validateAppID("com.bad && id") == nil)
        #expect(MobileControlValidator.validateURL("https://example.com")?.absoluteString == "https://example.com")
        #expect(MobileControlValidator.validateURL("file:///etc/passwd") == nil)
        #expect(MobileControlValidator.validateKey("back") == "BACK")
        #expect(MobileControlValidator.validateKey("POWER;id") == nil)
        #expect(MobileControlValidator.validateCoordinate(500) == 500)
        #expect(MobileControlValidator.validateCoordinate(9999) == nil)

        let xml = #"""
        <hierarchy>
          <node class="android.widget.Button" text="Sign In" content-desc="" clickable="true" bounds="[10,20][100,60]" />
          <node class="android.widget.TextView" text="" content-desc="Settings" clickable="true" bounds="[10,80][100,120]" />
        </hierarchy>
        """#
        let tree = MobileControlValidator.parseAndroidUITreeXML(xml)
        #expect(tree.contains("#1 Button \"Sign In\" [10,20][100,60] (clickable)"))
        #expect(tree.contains("#2 TextView \"Settings\" [10,80][100,120] (clickable)"))
    }

    @Test("FastGUICommandParser parses web_search, mobile_control, and handoff")
    func parserWebMobileHandoff() {
        var parser = FastGUICommandParser()
        let out = parser.consume("""
        web_search "macOS accessibility"
        mobile_control "android" "tap" "emulator-5554" 120 340
        handoff "Sign in to GitHub" "Google Chrome"
        """ + "\n")
        #expect(out.count == 3)
        #expect(out[0] == .webSearch(query: "macOS accessibility", maxResults: 5))
        #expect(out[1] == .mobileControl(platform: "android", action: "tap", deviceID: "emulator-5554", target: nil, x: 120, y: 340, x2: nil, y2: nil, text: nil))
        #expect(out[2] == .handoff(reason: "Sign in to GitHub", appName: "Google Chrome"))
    }
}
