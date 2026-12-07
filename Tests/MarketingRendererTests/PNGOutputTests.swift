import Foundation
import Testing
@testable import MarketingRenderer

/// `--format png`: RGB PNG for an opaque `bg_color`, RGBA PNG when `bg_color` has transparency.
@Suite struct PNGOutputTests {
    private static let layout = try! MarketingLayout.decode(
        from: Data(contentsOf: marketingExamplesRoot.appendingPathComponent("layouts/large-header.json"))
    )

    private func content(bgColor: String) -> MarketingContent {
        MarketingContent(
            width: 400, height: 860, header: RichText("Hello"), images: [], footer: RichText(""), tags: [],
            bgColor: bgColor, bgImage: BackgroundImage(), bezel: PhoneBezel(), laurel: LaurelImages()
        )
    }

    private func render(bgColor: String, format: MarketingImageFormat) async throws -> RenderResult {
        try await renderMarketingImage(
            layout: Self.layout, content: content(bgColor: bgColor),
            options: RenderOptions(font: testFontPath, textColor: "#333333", format: format)
        )
    }

    /// PNG color type from the IHDR chunk: 2 is RGB, 6 is RGBA.
    private func pngColorType(_ data: Data) -> UInt8? {
        let bytes = [UInt8](data)
        guard bytes.count > 25, bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) else { return nil }
        return bytes[25]
    }

    @Test func opaqueBackgroundWritesRGBWithoutAlpha() async throws {
        let result = try await render(bgColor: "#123456", format: .png)
        #expect(result.format == .png)
        #expect(pngColorType(result.imageData) == 2)
        let image = try ImageCodec.decode(result.imageData, from: "out.png")
        #expect(image.width == 400 && image.height == 860)
        #expect(Array(image.pixels[0..<4]) == [0x12, 0x34, 0x56, 255])
    }

    @Test func transparentBackgroundWritesRGBA() async throws {
        let result = try await render(bgColor: "transparent", format: .png)
        #expect(pngColorType(result.imageData) == 6)
        let image = try ImageCodec.decode(result.imageData, from: "out.png")
        #expect(image.pixels[3] == 0)
        // The header text is still drawn.
        #expect(stride(from: 3, to: image.pixels.count, by: 4).contains { image.pixels[$0] == 255 })
    }

    @Test func partlyTransparentBackgroundKeepsItsAlpha() async throws {
        let result = try await render(bgColor: "#FF000080", format: .png)
        #expect(pngColorType(result.imageData) == 6)
        let image = try ImageCodec.decode(result.imageData, from: "out.png")
        #expect(image.pixels[3] == 0x80)
        #expect(abs(Int(image.pixels[0]) - 0x80) <= 1)
    }

    @Test func transparentBackgroundIsRejectedForJPEG() async {
        await #expect(throws: MarketingRenderError.self) {
            try await render(bgColor: "#FFFFFF00", format: .jpeg)
        }
    }

    @Test func jpegStaysTheDefault() async throws {
        let result = try await renderMarketingImage(
            layout: Self.layout, content: content(bgColor: "#FFFFFF"), options: RenderOptions(font: testFontPath)
        )
        #expect(result.format == .jpeg)
        #expect([UInt8](result.imageData.prefix(2)) == [0xFF, 0xD8])
    }

    @Test func parsesBackgroundColors() throws {
        #expect(try RGBColor.background("").alpha == 1)
        #expect(try RGBColor.background("#fff").color == .white)
        #expect(try RGBColor.background(" Transparent ").alpha == 0)
        let parsed = try RGBColor.background("#33669980")
        #expect(parsed.color.description == "#336699")
        #expect(parsed.alpha == Double(0x80) / 255)
        for invalid in ["#12345", "#1234567G", "red"] {
            #expect(throws: MarketingRenderError.self) { try RGBColor.background(invalid) }
        }
    }

    @Test func fileRenderDefaultsToThePNGExtension() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("png-output-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let contentURL = folder.appendingPathComponent("header.json")
        try content(bgColor: "#FFFFFF").encodedJSON().write(to: contentURL)
        let layoutPath = marketingExamplesRoot.appendingPathComponent("layouts/large-header.json").path
        let result = try await renderMarketingImage(layout: layoutPath, content: contentURL.path, font: testFontPath, format: .png)
        #expect(result.outputURL.lastPathComponent == "header-large-header.png")
        #expect(pngColorType(try Data(contentsOf: result.outputURL)) == 2)
    }
}
