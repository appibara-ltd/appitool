import Foundation
import Testing
@testable import MarketingRenderer

private func near(_ pixel: (r: Int, g: Int, b: Int), _ r: Int, _ g: Int, _ b: Int, tolerance: Int = 6) -> Bool {
    abs(pixel.r - r) <= tolerance && abs(pixel.g - g) <= tolerance && abs(pixel.b - b) <= tolerance
}

@Suite struct RenderCacheTests {
    static let layout: MarketingLayout = {
        var layout = try! MarketingLayout.fixture(id: 1)
        layout.images = [.init(width: 400, anchor: .topCenter, x: 645, y: 500)]
        return layout
    }()

    private func content(screenshot: String = "shot", bezel: String = "frame") -> MarketingContent {
        MarketingContent(
            width: 1290, height: 2796, header: "Cached", images: [ScreenshotImage(path: screenshot)],
            bgColor: "#FFFFFF", bezel: PhoneBezel(path: bezel)
        )
    }

    private func options(files: [String: Data], cache: RenderCache?) -> RenderOptions {
        RenderOptions(font: TestFont.roboto.path, files: files, cache: cache)
    }

    @Test func filesAreUsedByName() async throws {
        let files = ["shot": solidPNG(width: 1000, height: 1000, red: 1, green: 0, blue: 0), "frame": BezelTests.bezelPNG]
        let result = try await renderMarketingImage(layout: Self.layout, content: content(), options: options(files: files, cache: nil))
        let image = try DecodedImage(result.imageData)
        #expect(near(image.pixel(x: 645, y: 966), 255, 0, 0)) // screen center
    }

    @Test func cachedRenderMatchesAnUncachedOne() async throws {
        let files = ["shot": solidPNG(width: 1000, height: 1000, red: 0, green: 0, blue: 1), "frame": BezelTests.bezelPNG]
        let cache = RenderCache()
        let plain = try await renderMarketingImage(layout: Self.layout, content: content(), options: options(files: files, cache: nil))
        let first = try await renderMarketingImage(layout: Self.layout, content: content(), options: options(files: files, cache: cache))
        let second = try await renderMarketingImage(layout: Self.layout, content: content(), options: options(files: files, cache: cache))
        #expect(first.imageData == plain.imageData)
        #expect(second.imageData == plain.imageData)
        #expect(cache.imageCount == 2)
        #expect(cache.scaledCount > 0) // the screenshot and frame shrunk to their slot
    }

    @Test func downscaledImagesAreKeptPerSize() throws {
        let cache = RenderCache()
        let png = solidPNG(width: 100, height: 100, red: 1, green: 0, blue: 0)
        let image = try cache.image(for: png) { try ImageLoader.decode(png, from: "test") }
        #expect(image.validCacheTag != nil)
        let first = image.downscaled(width: 50, height: 50)
        let second = image.downscaled(width: 50, height: 50)
        _ = image.downscaled(width: 25, height: 25)
        #expect(first.pixels == second.pixels)
        #expect(cache.scaledCount == 2)
        // A changed copy no longer matches the cached versions.
        var changed = image
        changed.pixels[0] = 0
        #expect(changed.validCacheTag == nil)
        _ = changed.downscaled(width: 50, height: 50)
        #expect(cache.scaledCount == 2)
    }

    /// Entries are keyed by bytes: a file replaced under the same name is decoded again.
    @Test func replacedFileIsNotServedFromTheCache() async throws {
        let cache = RenderCache()
        let red = ["shot": solidPNG(width: 1000, height: 1000, red: 1, green: 0, blue: 0), "frame": BezelTests.bezelPNG]
        let green = ["shot": solidPNG(width: 1000, height: 1000, red: 0, green: 1, blue: 0), "frame": BezelTests.bezelPNG]
        _ = try await renderMarketingImage(layout: Self.layout, content: content(), options: options(files: red, cache: cache))
        let result = try await renderMarketingImage(layout: Self.layout, content: content(), options: options(files: green, cache: cache))
        let image = try DecodedImage(result.imageData)
        #expect(near(image.pixel(x: 645, y: 966), 0, 255, 0))
        #expect(cache.imageCount == 3)
    }

    @Test func evictsLeastRecentlyUsedImagesPastTheLimit() throws {
        // Each 10x10 image is 400 bytes; the limit holds two.
        let cache = RenderCache(maxImageBytes: 800)
        let pngs = (0..<3).map { solidPNG(width: 10, height: 10, red: Double($0) / 2, green: 0, blue: 0) }
        var decodes = 0
        func load(_ data: Data) throws {
            _ = try cache.image(for: data) {
                decodes += 1
                return try ImageLoader.decode(data, from: "test")
            }
        }
        try load(pngs[0])
        try load(pngs[1])
        try load(pngs[0]) // hit: pngs[1] is now the oldest
        try load(pngs[2]) // evicts pngs[1]
        #expect(decodes == 3)
        #expect(cache.imageCount == 2)
        try load(pngs[0])
        #expect(decodes == 3)
        try load(pngs[1])
        #expect(decodes == 4)
    }

    @Test func fontSetIsLoadedOnce() async throws {
        let cache = RenderCache()
        let data = try Data(contentsOf: URL(fileURLWithPath: TestFont.roboto.path))
        let files = ["font": data]
        let first = try await FontProvider.load("font", files: files, cache: cache)
        let second = try await FontProvider.load("font", files: files, cache: cache)
        #expect(first === second)
        let uncached = try await FontProvider.load("font", files: files)
        #expect(uncached !== first)
    }

    @Test func rawPixelsAreThoseOfThePNG() async throws {
        let files = ["shot": solidPNG(width: 1000, height: 1000, red: 1, green: 0, blue: 0), "frame": BezelTests.bezelPNG]
        for color in ["#336699", "#33669980"] {
            var content = content()
            (content.width, content.height, content.bgColor) = (645, 1398, color)
            var options = options(files: files, cache: nil)
            options.format = .png
            let png = try await renderMarketingImage(layout: Self.layout, content: content, options: options)
            options.rawPixels = true
            let raw = try await renderMarketingImage(layout: Self.layout, content: content, options: options)
            #expect(raw.imageData.count == 645 * 1398 * 4)
            let decoded = try ImageLoader.decode(png.imageData, from: "png")
            var pixels = [UInt8](raw.imageData)
            let same = pixels.withUnsafeMutableBufferPointer {
                ImageCodec.premultipliedAndOriented($0.baseAddress!, width: 645, height: 1398, orientation: 1)
            }
            #expect(decoded.pixels == same.pixels)
        }
    }

    @Test func finishedPartsAreDroppedPastTheLimit() {
        let cache = RenderCache()
        func key(_ width: Int) -> RenderCache.PictureKey {
            .backdrop(.init(content: MarketingContent(width: width), layoutSize: .init(width: 1, height: 1), slots: [], images: [], bezels: []))
        }
        // Four of these fill the 96 MB.
        let picture = RasterImage(width: 3072, height: 2048)
        for width in 1...4 { cache.storePicture(picture, for: key(width)) }
        #expect(cache.picture(for: key(1)) != nil) // now 2 is the oldest
        cache.storePicture(picture, for: key(5))
        #expect(cache.pictureCount == 4)
        #expect(cache.picture(for: key(2)) == nil)
        #expect(cache.picture(for: key(1)) != nil)
        cache.removeAll()
        #expect(cache.pictureCount == 0)
    }

    @Test func removeAllEmptiesTheCache() async throws {
        let cache = RenderCache()
        _ = try cache.image(for: BezelTests.bezelPNG) { try ImageLoader.decode(BezelTests.bezelPNG, from: "test") }
        #expect(cache.imageCount == 1)
        cache.removeAll()
        #expect(cache.imageCount == 0)
        #expect(cache.scaledCount == 0)
    }
}

@Suite struct RenderTimingTests {
    @Test func renderReportsItsStages() async throws {
        let content = MarketingContent(
            width: 1290, height: 2796, header: "Timed",
            images: [ScreenshotImage(path: solidPNG(width: 1179, height: 2556, red: 1, green: 0, blue: 0).base64EncodedString())],
            bgColor: "#FFFFFF"
        )
        let result = try await renderMarketingImage(
            layout: try MarketingLayout.fixture(id: 1), content: content, options: RenderOptions(font: TestFont.roboto.path)
        )
        let stages = result.timings.map(\.stage)
        #expect(stages.first == "load images and fonts")
        #expect(stages.contains("background color"))
        #expect(stages.contains("downscaling"))
        #expect(stages.contains("text layout"))
        #expect(stages.last == "jpeg encoding")
        #expect(result.timings.allSatisfy { $0.milliseconds >= 0 })
    }

    @Test func nestedStagesCountOnlyTheirOwnTime() {
        let timer = StageTimer()
        timer.measure("outer") {
            timer.measure("inner") { usleep(20_000) }
        }
        let timings = Dictionary(uniqueKeysWithValues: timer.timings.map { ($0.stage, $0.milliseconds) })
        #expect((timings["inner"] ?? 0) >= 15)
        #expect((timings["outer"] ?? 100) < 15)
    }
}
