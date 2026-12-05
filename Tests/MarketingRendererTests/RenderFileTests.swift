import Foundation
import Testing
@testable import MarketingRenderer

/// `renderMarketingImage(layout:content:output:...)`: the file-based entry point a command calls.
@Suite struct RenderFileTests {
    private let layout = marketingExamplesRoot.appendingPathComponent("layouts/large-header.json").path

    /// A fresh folder with a content file that uses a background image by a relative path.
    private func makeContentFolder(name: String = "promo") throws -> (folder: URL, content: URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("render-file-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let background = RasterImage(width: 4, height: 4, pixels: [UInt8](repeating: 200, count: 64))
        try ImageCodec.encodePNG(background).write(to: folder.appendingPathComponent("bg.png"))
        let content = MarketingContent(
            width: 1290, height: 2796, header: "Hello", images: [], footer: "", tags: [], bgColor: "#FFFFFF",
            bgImage: BackgroundImage(path: "bg.png"), bezel: PhoneBezel(), laurel: LaurelImages()
        )
        let contentURL = folder.appendingPathComponent("\(name).json")
        try content.encodedJSON().write(to: contentURL)
        return (folder, contentURL)
    }

    /// Without `output`, the JPEG goes next to the content file as `<content>-<layout>.jpg`;
    /// the relative background path is found in the content file's folder.
    @Test func writesNextToTheContentByDefault() async throws {
        let (folder, content) = try makeContentFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let result = try await renderMarketingImage(layout: layout, content: content.path, font: testFontPath)
        #expect(result.outputURL.path == folder.appendingPathComponent("promo-large-header.jpg").path)
        let image = try ImageCodec.decode(try Data(contentsOf: result.outputURL), from: "out.jpg")
        #expect(image.width == 1290 && image.height == 2796)
        #expect(result.warnings.isEmpty)
        #expect(result.textColors["header"] != nil)
    }

    /// Missing folders of `output` are created.
    @Test func createsTheOutputFolder() async throws {
        let (folder, content) = try makeContentFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent("out/nested/image.jpg")
        let result = try await renderMarketingImage(layout: layout, content: content.path, output: output.path, font: testFontPath, quality: 0.5)
        #expect(result.outputURL.path == output.path)
        #expect(FileManager.default.fileExists(atPath: output.path))
    }

    @Test func missingContentThrows() async {
        await #expect(throws: MarketingRenderError.contentNotFound("/nonexistent/content.json")) {
            try await renderMarketingImage(layout: layout, content: "/nonexistent/content.json", font: testFontPath)
        }
    }

    @Test(arguments: [-0.1, 1.5])
    func qualityOutOfRangeThrows(_ quality: Double) async {
        await #expect(throws: MarketingRenderError.invalidQuality(quality)) {
            try await renderMarketingImage(layout: layout, content: "/nonexistent/content.json", quality: quality)
        }
    }

    @Test func layoutNameFromPathOrURL() {
        #expect(layoutName("layouts/large-header.json") == "large-header")
        #expect(layoutName("~/layouts/wide.json") == "wide")
        #expect(layoutName("https://example.com/layouts/7.json?v=2") == "7")
        #expect(layoutName("file:///tmp/a/b.json") == "b")
    }

    /// Existing font files become absolute paths (relative to the current folder, not the
    /// content file's); URLs, data URLs and anything that isn't a file pass through.
    @Test func fontPaths() {
        #expect(fontPath(testFontPath) == testFontPath)
        #expect(fontPath(" https://example.com/Inter.ttf ") == "https://example.com/Inter.ttf")
        #expect(fontPath("data:font/ttf;base64,AAAA") == "data:font/ttf;base64,AAAA")
        #expect(fontPath("AAEAAAALAIAAAwAwT1MvMg==") == "AAEAAAALAIAAAwAwT1MvMg==")
        let cwd = FileManager.default.currentDirectoryPath
        if testFontPath.hasPrefix(cwd + "/") {
            let relative = String(testFontPath.dropFirst(cwd.count + 1))
            #expect(fontPath(relative) == testFontPath)
        }
    }
}
