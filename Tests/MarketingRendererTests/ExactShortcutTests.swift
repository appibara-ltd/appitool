import Foundation
import Testing
@testable import MarketingRenderer

/// The speed shortcuts (skipping transparent samples, the row-order vertical blur, opaque
/// gradient pixels, cached shadows and downscales) must not change a single byte: each case
/// is rendered with them (twice, the second time from the cache) and with all of them off.
@Suite struct ExactShortcutTests {
    static let assets = repoRoot.appendingPathComponent("examples/marketing/assets")

    struct Case: CustomTestStringConvertible, Sendable {
        let layout: String
        let content: String
        var testDescription: String { layout }
    }

    static let cases: [Case] = [
        // Rotated phones in frames, shadows, opaque linear gradient (covers the background color).
        Case(layout: "two-phones-rotated", content: #"""
        {"width":1290,"height":2796,"header":"Exact","footer":"Same bytes",
         "images":[{"path":"shot-a"},{"path":"shot-b","bezel":"frame-b"}],
         "bezel":{"path":"frame-a"},
         "bg_color":"#FF0000",
         "bg_gradient":{"type":"linear","angle":160,"stops":[{"color":"#1A0B2E","position":0},{"color":"#4A1A5C","position":1}]}}
        """#),
        // Frameless rounded screenshots, shadows, semi-transparent radial gradient above a background image.
        Case(layout: "frameless-pair", content: #"""
        {"width":1290,"height":2796,"header":"Frameless",
         "images":[{"path":"shot-a","corner_radius":60},{"path":"shot-b","corner_radius":60,"opacity":0.8}],
         "bg_color":"#EEF3E2","bg_image":{"path":"background","opacity":0.7},
         "bg_gradient":{"type":"radial","layer":"above_image","center_x":0.5,"center_y":0.3,"radius":0.6,
                        "stops":[{"color":"#FFFFFF","position":0,"opacity":0.6},{"color":"#000000","position":1,"opacity":0}]}}
        """#),
        // Three tilted phones with different shadows, plain background.
        Case(layout: "three-phones-fan", content: #"""
        {"width":1290,"height":2796,"header":"Fan",
         "images":[{"path":"shot-a"},{"path":"shot-b"},{"path":"shot-a","bezel":"frame-b"}],
         "bezel":{"path":"frame-a"},"bg_color":"#101828"}
        """#),
    ]

    static func files() throws -> [String: Data] {
        func asset(_ path: String) throws -> Data { try Data(contentsOf: assets.appendingPathComponent(path)) }
        return [
            "shot-a": try asset("screenshot-blue.png"),
            "shot-b": try asset("screenshot-green.png"),
            "frame-a": try asset("iphone-bezels/iPhone 17 Pro Max/silver.png"),
            "frame-b": try asset("bezel-phone.png"),
            "background": try asset("background-sunrise.png"),
        ]
    }

    private func render(_ testCase: Case, cache: RenderCache?) async throws -> Data {
        let layout = try MarketingLayout.decode(from: Data(contentsOf: repoRoot.appendingPathComponent("examples/marketing/layouts/\(testCase.layout).json")))
        let content = try MarketingContent.decode(from: Data(testCase.content.utf8))
        let options = RenderOptions(font: TestFont.roboto.path, files: try Self.files(), cache: cache)
        return try await renderMarketingImage(layout: layout, content: content, options: options).imageData
    }

    @Test(arguments: cases)
    func shortcutsGiveIdenticalBytes(_ testCase: Case) async throws {
        let cache = RenderCache()
        let fast = try await render(testCase, cache: cache)
        let cached = try await render(testCase, cache: cache)
        let plain = try await Canvas.$skipsTransparentSamples.withValue(false) {
            try await ShadowBlur.$columnsInRowOrder.withValue(false) {
                try await GradientFill.$opaqueShortcuts.withValue(false) {
                    try await render(testCase, cache: nil)
                }
            }
        }
        #expect(fast == plain)
        #expect(cached == plain)
        #expect(cache.shadowCount > 0)
    }

    @Test func rowOrderBlurMatchesColumnOrder() {
        let width = 97, height = 61
        var values = (0..<(width * height)).map { Float(($0 * 7919) % 255) / 255 }
        var reference = values
        ShadowBlur.gaussian(&values, width: width, height: height, sigma: 9)
        ShadowBlur.$columnsInRowOrder.withValue(false) {
            ShadowBlur.gaussian(&reference, width: width, height: height, sigma: 9)
        }
        #expect(values == reference)
    }

    @Test func transparentTilesMatchTheBicubicFootprint() throws {
        // 40x40, transparent except one opaque pixel at (20, 20).
        var pixels = [UInt8](repeating: 0, count: 40 * 40 * 4)
        pixels[(20 * 40 + 20) * 4 + 3] = 255
        let tiles = try #require(TransparentTiles(RasterImage(width: 40, height: 40, pixels: pixels)))
        #expect(!tiles.isClear(around: 20.5, 20.5))
        #expect(tiles.isClear(around: 2.5, 2.5))
        #expect(tiles.isClear(around: -100, -100)) // clamped to the transparent corner
        #expect(TransparentTiles(RasterImage(width: 4, height: 4, color: (255, 0, 0, 255))) == nil)
    }
}
