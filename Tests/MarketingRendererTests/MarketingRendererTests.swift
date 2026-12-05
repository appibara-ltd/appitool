import Foundation
import Testing
@testable import MarketingRenderer

// Swift Testing has its own `Tag` type.
private typealias Tag = MarketingRenderer.Tag

// MARK: - Helpers

/// Renders with one of the test layouts below.
private func renderMarketingImage(
    layoutId: Int, content: MarketingContent, options: RenderOptions = RenderOptions()
) async throws -> RenderResult {
    try await MarketingRenderer.renderMarketingImage(layout: MarketingLayout.fixture(id: layoutId), content: content, options: options)
}

/// Counts dark pixels in the left and right halves of a horizontal band (fractions of the height).
private func inkCounts(_ image: DecodedImage, yFrom: Double, yTo: Double) -> (left: Int, right: Int) {
    var left = 0, right = 0
    for y in stride(from: Int(yFrom * Double(image.height)), to: Int(yTo * Double(image.height)), by: 2) {
        for x in stride(from: 0, to: image.width, by: 2) {
            let p = image.pixel(x: x, y: y)
            if p.r + p.g + p.b < 300 { if x < image.width / 2 { left += 1 } else { right += 1 } }
        }
    }
    return (left, right)
}

private func isClose(_ pixel: (r: Int, g: Int, b: Int), _ r: Int, _ g: Int, _ b: Int, tolerance: Int = 6) -> Bool {
    abs(pixel.r - r) <= tolerance && abs(pixel.g - g) <= tolerance && abs(pixel.b - b) <= tolerance
}

/// Small laurel branch images (an opaque ellipse) as base64, used by default so laurel tags render.
private let testLaurel: LaurelImages = {
    let branch = alphaPNG(width: 40, height: 100) { context in
        context.setFillColor(TestColor(gray: 0, alpha: 1))
        context.fillEllipse(in: CGRect(x: 0, y: 0, width: 40, height: 100))
    }.base64EncodedString()
    return LaurelImages(leading: branch, trailing: branch)
}()

private func content(
    header: String = "", image: String = "", images: [ScreenshotImage]? = nil, footer: String = "", tags: [String] = [], tagObjects: [Tag]? = nil,
    bgColor: String = "#EEF3E2", bgImage: BackgroundImage = BackgroundImage(), bezel: PhoneBezel = PhoneBezel(),
    laurel: LaurelImages = testLaurel, width: Int = 1290, height: Int = 2796
) -> MarketingContent {
    MarketingContent(
        width: width, height: height, header: header,
        images: images ?? (image.isEmpty ? [] : [ScreenshotImage(path: image)]), footer: footer,
        tags: tagObjects ?? tags.map { Tag(text: $0) }, bgColor: bgColor, bgImage: bgImage, bezel: bezel, laurel: laurel
    )
}

// MARK: - Content

@Suite struct ContentTests {
    @Test func decodesFullContent() throws {
        let json = ##"{"width":1290,"height":2796,"header":"Hi","images":[],"footer":"","tags":[{"text":"A","style":"","max_lines":0},{"text":"B","style":"Laurel","max_lines":2}],"bg_color":"#fff","bg_image":{"path":"bg.png","position":"Bottom  Right","offset_x":-10,"offset_y":20.5,"opacity":1},"bezel":{"path":""},"laurel":{"leading":"","trailing":""}}"##
        let decoded = try MarketingContent.decode(from: Data(json.utf8))
        #expect(decoded == MarketingContent(
            width: 1290, height: 2796, header: "Hi", tags: [Tag(text: "A"), Tag(text: "B", style: .laurel, maxLines: 2)], bgColor: "#fff",
            bgImage: BackgroundImage(path: "bg.png", position: .bottomRight, offsetX: -10, offsetY: 20.5)
        ))
    }

    @Test func missingKeyIsAReadableError() {
        let json = #"{"width":1290,"height":2796,"header":"","images":[],"tags":[],"bg_color":"","bg_image":{"path":"","position":"","offset_x":0,"offset_y":0,"opacity":1},"bezel":{"path":""},"laurel":{"leading":"","trailing":""}}"#
        #expect(throws: MarketingRenderError.invalidContent("missing key \"footer\" (all keys must be present, use \"\" or [] for empty values)")) {
            try MarketingContent.decode(from: Data(json.utf8))
        }
    }

    @Test func templateHasEveryKey() throws {
        let object = try JSONSerialization.jsonObject(with: MarketingContent.emptyTemplate.encodedJSON()) as? [String: Any]
        #expect(Set(object?.keys ?? [:].keys) == ["width", "height", "header", "images", "footer", "tags", "bg_color", "bg_image", "bezel", "laurel"])
        #expect((object?["laurel"] as? [String: Any])?.keys.sorted() == ["leading", "trailing"])
        #expect((object?["bezel"] as? [String: Any])?["path"] as? String == "")
        let bgImage = object?["bg_image"] as? [String: Any]
        #expect(Set(bgImage?.keys ?? [:].keys) == ["path", "position", "offset_x", "offset_y", "opacity"])
        #expect(bgImage?["opacity"] as? Double == 1)
    }
}

// MARK: - Color

@Suite struct ColorTests {
    @Test func parsesHexFormats() throws {
        #expect(try RGBColor(hex: "#EEF3E2").description == "#EEF3E2")
        #expect(try RGBColor(hex: "eef3e2").description == "#EEF3E2")
        #expect(try RGBColor(hex: " #abc ").description == "#AABBCC")
    }

    @Test(arguments: ["", "#12345", "#GGGGGG", "red", "#1234567"])
    func rejectsInvalidHex(_ value: String) {
        #expect(throws: MarketingRenderError.invalidColor(value)) { try RGBColor(hex: value) }
    }

    @Test func picksReadableTextColor() throws {
        #expect(try RGBColor(hex: "#EEF3E2").readableTextColor == .darkText)
        #expect(try RGBColor(hex: "#FFFFFF").readableTextColor == .darkText)
        #expect(try RGBColor(hex: "#1B1B3A").readableTextColor == .white)
        #expect(try RGBColor(hex: "#000000").readableTextColor == .white)
    }
}

// MARK: - Rendering

@Suite struct RenderTests {
    @Test(arguments: MarketingLayout.fixtureIDs)
    func emptyContentRendersBackgroundOnly(_ layoutId: Int) async throws {
        let result = try await renderMarketingImage(layoutId: layoutId, content: content(bgColor: "#336699"))
        #expect(result.warnings.isEmpty)
        let image = try DecodedImage(result.jpegData)
        #expect(image.width == 1290 && image.height == 2796)
        for (x, y) in [(10, 10), (645, 1398), (1280, 2786)] {
            #expect(isClose(image.pixel(x: x, y: y), 0x33, 0x66, 0x99))
        }
    }

    @Test func emptyBackgroundIsWhite() async throws {
        let result = try await renderMarketingImage(layoutId: 1, content: content(bgColor: ""))
        #expect(isClose(try DecodedImage(result.jpegData).pixel(x: 5, y: 5), 255, 255, 255))
    }

    @Test(arguments: [(0, 0), (1290, 99), (9000, 2796)])
    func invalidSizeThrows(_ size: (Int, Int)) async {
        await #expect(throws: MarketingRenderError.invalidSize(width: size.0, height: size.1)) {
            try await renderMarketingImage(layoutId: 1, content: content(width: size.0, height: size.1))
        }
    }

    @Test func invalidTextColorThrows() async {
        await #expect(throws: MarketingRenderError.invalidColor("nope")) {
            try await renderMarketingImage(layoutId: 1, content: content(), options: RenderOptions(textColor: "nope"))
        }
    }

    @Test func unknownFontThrows() async {
        await #expect(throws: MarketingRenderError.fontNotFound("No-Such-Font-XYZ")) {
            try await renderMarketingImage(layoutId: 1, content: content(), options: RenderOptions(font: "No-Such-Font-XYZ"))
        }
    }

    /// Without a font (nil or blank), the system font is used; with none installed, it fails.
    @Test(arguments: [nil, "  "] as [String?])
    func missingFontUsesTheSystemFont(_ font: String?) async throws {
        let options = RenderOptions(font: font)
        if FontProvider.systemFontFace != nil {
            let result = try await renderMarketingImage(layoutId: 1, content: content(header: "Hello"), options: options)
            #expect(!result.jpegData.isEmpty)
        } else {
            await #expect(throws: MarketingRenderError.fontRequired) {
                try await renderMarketingImage(layoutId: 1, content: content(), options: options)
            }
        }
    }

    @Test func systemFontIsTheMainFontOnlyWhenNoneIsGiven() async throws {
        if let system = FontProvider.systemFontFace {
            #expect(try await FontProvider.load(nil).faces[0] === system)
            #expect(!system.hasColorGlyphs)
        }
        #expect(try await FontProvider.load(testFontPath).faces[0].source == testFontPath)
        await #expect(throws: MarketingRenderError.fontRequired) {
            try await FontProvider.load(nil, systemFont: nil)
        }
    }

    /// Color (emoji) fonts and missing files are skipped when looking for the system font.
    @Test func systemFontLookupSkipsMissingAndColorFonts() throws {
        let colrv1 = TestFont.emojiCOLRv1.path
        let found = FontProvider.firstFace(in: ["/nonexistent/Sans.ttf", colrv1, testFontPath]) { !$0.hasColorGlyphs }
        #expect(found?.source == testFontPath)
    }

    @Test func nonFontFileThrows() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("not-a-font-\(UUID().uuidString).ttf")
        try Data("hello".utf8).write(to: path)
        defer { try? FileManager.default.removeItem(at: path) }
        await #expect(throws: MarketingRenderError.invalidFont(path.path)) {
            try await renderMarketingImage(layoutId: 1, content: content(header: "Hi"), options: RenderOptions(font: path.path))
        }
    }

    @Test(arguments: MarketingLayout.fixtureIDs)
    func shortTextsFitWithoutWarnings(_ layoutId: Int) async throws {
        let result = try await renderMarketingImage(
            layoutId: layoutId,
            content: content(header: "The only writing app you'll need.", footer: "Edit and proofread with our built-in grammar and style check.", tags: ["Apple Design Award", "App of the Day"])
        )
        #expect(result.warnings.isEmpty)
    }

    @Test(arguments: MarketingLayout.fixtureIDs)
    func longHeaderIsTruncated(_ layoutId: Int) async throws {
        let long = String(repeating: "This headline is far too long for the template. ", count: 10)
        let result = try await renderMarketingImage(layoutId: layoutId, content: content(header: long, footer: long))
        #expect(result.warnings.contains(.textTruncated(field: "header")))
        #expect(result.warnings.contains(.textTruncated(field: "footer")))
    }

    @Test func tagsThatDoNotFitAreDropped() async throws {
        let tags = (1...12).map { "Award number \($0)" }
        let result = try await renderMarketingImage(layoutId: 1, content: content(tags: tags))
        let dropped = result.warnings.compactMap { warning -> (Int, Int)? in
            if case .tagsDropped(let drawn, let total) = warning { return (drawn, total) }
            return nil
        }
        #expect(dropped.count == 1)
        #expect(dropped.first?.1 == 12)
        #expect((dropped.first?.0 ?? 0) >= 1 && (dropped.first?.0 ?? 99) < 12)
    }

    @Test func blankTagsAreIgnored() async throws {
        let result = try await renderMarketingImage(layoutId: 1, content: content(tags: ["", "  ", "Editors' Choice"]))
        #expect(result.warnings.isEmpty)
    }

    // Layout 1 header slot: y 5.5%–22.5%. Layout 3 tags slot: y 89.5%–94.5%.
    @Test(arguments: [
        ("Hi", true, "right"),                     // Latin text, --rtl → right-aligned
        ("مرحبا", false, "left"),                  // Arabic text, no flag → left-aligned (language is not inspected)
        ("مرحبا", true, "right"),
        ("Hi", false, "left"),
    ])
    func headerAlignmentFollowsTheFlagOnly(_ input: (text: String, rtl: Bool, side: String)) async throws {
        let result = try await renderMarketingImage(
            layoutId: 1, content: content(header: input.text, bgColor: "#FFFFFF"), options: RenderOptions(rightToLeft: input.rtl)
        )
        // The test font has no Arabic: those letters are drawn as missing-glyph boxes and reported.
        let missing = input.text == "Hi" ? [] : [RenderWarning.missingGlyphs(field: "header", characters: String(Set(input.text).sorted()))]
        #expect(result.warnings == missing)
        let ink = inkCounts(try DecodedImage(result.jpegData), yFrom: 0.055, yTo: 0.225)
        #expect(input.side == "right" ? (ink.right > 0 && ink.left == 0) : (ink.left > 0 && ink.right == 0))
    }

    @Test(arguments: [false, true])
    func singleTagStartsFromTheFlagSide(_ rtl: Bool) async throws {
        let result = try await renderMarketingImage(
            layoutId: 3, content: content(tags: ["4.5 ★"], bgColor: "#FFFFFF"), options: RenderOptions(rightToLeft: rtl)
        )
        let ink = inkCounts(try DecodedImage(result.jpegData), yFrom: 0.895, yTo: 0.945)
        #expect(rtl ? (ink.right > 0 && ink.left == 0) : (ink.left > 0 && ink.right == 0))
    }

    @Test func unusualAspectRatioWarns() async throws {
        let result = try await renderMarketingImage(layoutId: 1, content: content(width: 2000, height: 2000))
        #expect(result.warnings.contains(.unusualAspectRatio(width: 2000, height: 2000)))
    }
}

// MARK: - Image placement and sources

@Suite struct ImageTests {
    let redPNG = solidPNG(width: 1179, height: 2556, red: 1, green: 0, blue: 0)

    /// SOI and SOF0 markers of a 20000×20000 RGB JPEG: a valid header with no pixel data.
    private let hugeJPEGHeader = Data([
        0xFF, 0xD8, 0xFF, 0xC0, 0x00, 0x11, 0x08, 0x4E, 0x20, 0x4E, 0x20, 0x03,
        0x01, 0x11, 0x00, 0x02, 0x11, 0x00, 0x03, 0x11, 0x00,
    ])

    /// The size comes from the header, so a huge image is rejected before any pixel is allocated.
    @Test func imagesOverThePixelLimitAreRejectedFromTheHeader() throws {
        let size = try #require(ImageCodec.dimensions(of: hugeJPEGHeader))
        #expect(size.width == 20000 && size.height == 20000)
        #expect(size.width * size.height > RenderLimits.maxImagePixels)
        #expect(throws: MarketingRenderError.imageTooLarge(source: "huge.jpg", width: 20000, height: 20000)) {
            try ImageCodec.decode(hugeJPEGHeader, from: "huge.jpg")
        }
    }

    @Test func dimensionsOfNonImagesAreNil() {
        #expect(ImageCodec.dimensions(of: Data()) == nil)
        #expect(ImageCodec.dimensions(of: Data("hello".utf8)) == nil)
        let size = ImageCodec.dimensions(of: solidPNG(width: 7, height: 3, red: 0, green: 0, blue: 1))
        #expect(size?.width == 7 && size?.height == 3)
    }

    /// Premultiplying and the EXIF orientation are applied in one pass (orientation 6:
    /// rotated 90° clockwise, so the left pixel of a 2×1 image ends up on top).
    @Test func orientationIsAppliedWhilePremultiplying() {
        var pixels: [UInt8] = [255, 0, 0, 255, 0, 0, 255, 128] // opaque red, half-transparent blue
        let upright = pixels.withUnsafeMutableBufferPointer {
            ImageCodec.premultipliedAndOriented($0.baseAddress!, width: 2, height: 1, orientation: 1)
        }
        #expect(upright.width == 2 && upright.height == 1)
        #expect(upright.pixels == [255, 0, 0, 255, 0, 0, 128, 128])
        let rotated = pixels.withUnsafeMutableBufferPointer {
            ImageCodec.premultipliedAndOriented($0.baseAddress!, width: 2, height: 1, orientation: 6)
        }
        #expect(rotated.width == 1 && rotated.height == 2)
        #expect(rotated.pixels == [255, 0, 0, 255, 0, 0, 128, 128])
        let mirrored = pixels.withUnsafeMutableBufferPointer {
            ImageCodec.premultipliedAndOriented($0.baseAddress!, width: 2, height: 1, orientation: 2)
        }
        #expect(mirrored.pixels == [0, 0, 128, 128, 255, 0, 0, 255])
    }

    @Test func layout1ImageBleedsOffTheBottom() async throws {
        let result = try await renderMarketingImage(
            layoutId: 1, content: content(image: "data:image/png;base64," + redPNG.base64EncodedString(), bgColor: "#FFFFFF")
        )
        let image = try DecodedImage(result.jpegData)
        #expect(isClose(image.pixel(x: 645, y: 2790), 255, 0, 0))   // bottom edge: screenshot
        #expect(isClose(image.pixel(x: 645, y: 900), 255, 255, 255)) // above image top (35%): background
        #expect(isClose(image.pixel(x: 20, y: 2790), 255, 255, 255)) // side margin: background
    }

    @Test func layout3ImageBleedsOffTheTop() async throws {
        let result = try await renderMarketingImage(
            layoutId: 3, content: content(image: redPNG.base64EncodedString(), bgColor: "#FFFFFF")
        )
        let image = try DecodedImage(result.jpegData)
        #expect(isClose(image.pixel(x: 645, y: 2), 255, 0, 0))       // top edge: screenshot
        #expect(isClose(image.pixel(x: 645, y: 1900), 255, 255, 255)) // below image bottom (66%): background
    }

    @Test func loadsFromFilePathRelativePathAndFileURL() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("shot.png")
        try redPNG.write(to: file)

        for source in [file.path, file.absoluteString] {
            let image = try await ImageLoader.load(source, baseDirectory: nil)
            #expect(image?.width == 1179)
        }
        let relative = try await ImageLoader.load("shot.png", baseDirectory: directory)
        #expect(relative?.height == 2556)
    }

    @Test func emptySourceMeansNoImage() async throws {
        #expect(try await ImageLoader.load("  ", baseDirectory: nil) == nil)
    }

    @Test(arguments: ["missing/shot.png", "not base64 at all!", "data:image/png,abc"])
    func unknownSourceThrows(_ source: String) async {
        await #expect(throws: MarketingRenderError.imageNotFound(source)) {
            try await ImageLoader.load(source, baseDirectory: nil)
        }
    }

    @Test func nonImageFileThrowsDecodeError() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try Data("hello".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        await #expect(throws: MarketingRenderError.imageDecodeFailed(file.path)) {
            try await ImageLoader.load(file.path, baseDirectory: nil)
        }
    }
}

// MARK: - Layout JSON

@Suite struct MarketingLayoutTests {
    let redPNG = solidPNG(width: 100, height: 200, red: 1, green: 0, blue: 0)

    /// The example layout files served by the docs site must stay valid.
    @Test(arguments: [
        "layouts/large-header.json", "layouts/small-header.json", "layouts/top-screenshot.json",
        "examples/custom-layout.json", "examples/two-phones-layout.json",
    ])
    func exampleLayoutFilesAreValid(_ path: String) throws {
        _ = try MarketingLayout.decode(from: Data(contentsOf: marketingExamplesRoot.appendingPathComponent(path)))
    }

    /// The example content files must stay valid, and their relative image paths must exist.
    @Test(arguments: ["arabic-rtl", "basic", "basic3", "bg-image", "empty", "long-text", "two-phones"])
    func exampleContentFilesAreValid(_ name: String) throws {
        let folder = marketingExamplesRoot.appendingPathComponent("examples")
        let content = try MarketingContent.decode(from: Data(contentsOf: folder.appendingPathComponent("\(name).json")))
        let paths = content.images.map(\.path) + [content.bgImage.path, content.bezel.path, content.laurel.leading, content.laurel.trailing]
        for path in paths where !path.isEmpty {
            #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent(path).path), "\(name).json: \(path) is missing")
        }
    }

    @Test(arguments: MarketingLayout.fixtureIDs)
    func exportRoundTrips(_ id: Int) throws {
        let layout = try MarketingLayout.fixture(id: id)
        #expect(try MarketingLayout.decode(from: layout.encodedJSON()) == layout)
    }

    private func jsonObject(_ layout: MarketingLayout) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: layout.encodedJSON()) as? [String: Any])
    }

    @Test func missingKeyNamesThePath() throws {
        var object = try jsonObject(MarketingLayout.fixture(id: 1))
        var header = try #require(object["header"] as? [String: Any])
        header.removeValue(forKey: "max_lines")
        object["header"] = header
        let data = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: MarketingRenderError.invalidLayout("missing key \"header.max_lines\"")) {
            try MarketingLayout.decode(from: data)
        }
    }

    @Test func unknownEnumValueIsRejected() throws {
        let json = String(decoding: try MarketingLayout.fixture(id: 1).encodedJSON(), as: UTF8.self)
            .replacingOccurrences(of: "\"space_between\"", with: "\"center\"")
        #expect {
            try MarketingLayout.decode(from: Data(json.utf8))
        } throws: { error in
            guard case .invalidLayout(let message) = error as? MarketingRenderError else { return false }
            return message.contains("tags.distribution")
        }
    }

    @Test(arguments: [
        ({ @Sendable (s: inout MarketingLayout) in s.version = 2 }, "unsupported version 2, expected 1"),
        ({ @Sendable (s: inout MarketingLayout) in s.header.frame.x = 300 }, "header.frame must be inside the 1290x2796 canvas"),
        ({ @Sendable (s: inout MarketingLayout) in s.tags.frame.height = 0 }, "tags.frame width and height must be greater than 0"),
        ({ @Sendable (s: inout MarketingLayout) in s.footer.font.minSize = 200 }, "footer.font needs 0 < min_size <= max_size"),
        ({ @Sendable (s: inout MarketingLayout) in s.header.maxLines = 0 }, "header.max_lines must be at least 1"),
        ({ @Sendable (s: inout MarketingLayout) in s.images[0].y = 5000 }, "images[0].y must be between 0 and the canvas height"),
        ({ @Sendable (s: inout MarketingLayout) in s.images[0].x = -1 }, "images[0].x must be between 0 and the canvas width"),
    ] as [(@Sendable (inout MarketingLayout) -> Void, String)])
    func invalidValuesAreRejected(_ input: (mutate: @Sendable (inout MarketingLayout) -> Void, message: String)) async throws {
        var layout = try MarketingLayout.fixture(id: 1)
        input.mutate(&layout)
        let data = try layout.encodedJSON()
        #expect(throws: MarketingRenderError.invalidLayout(input.message)) { try MarketingLayout.decode(from: data) }
        // Layouts built in code are validated at render time too.
        await #expect(throws: MarketingRenderError.invalidLayout(input.message)) {
            try await renderMarketingImage(layout: layout, content: content())
        }
    }

    @Test func loadsFromPathFileURLAndRelativePath() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("7.json")
        try MarketingLayout.fixture(id: 2).encodedJSON().write(to: file)

        for source in [file.path, file.absoluteString] {
            #expect(try await MarketingLayout.load(from: source) == MarketingLayout.fixture(id: 2))
        }
        #expect(try await MarketingLayout.load(from: "7.json", baseDirectory: directory) == MarketingLayout.fixture(id: 2))
    }

    @Test(arguments: ["missing/7.json", "file:///no/such/7.json", ""])
    func missingLayoutThrows(_ source: String) async {
        await #expect(throws: MarketingRenderError.layoutNotFound(source)) {
            try await MarketingLayout.load(from: source)
        }
    }

    /// A custom layout on a half-size canvas: the full-width image must scale to the full output width.
    @Test func customLayoutScalesToOutputSize() async throws {
        let layout = MarketingLayout(
            canvas: .init(width: 645, height: 1398),
            header: .init(frame: .init(x: 20, y: 20, width: 600, height: 200), font: .init(maxSize: 60, minSize: 30, weight: .black), lineHeight: 1, maxLines: 2),
            tags: .init(frame: .init(x: 20, y: 240, width: 600, height: 40), font: .init(size: 20, weight: .medium), minGap: 10, distribution: .leading),
            images: [.init(width: 645, anchor: .topCenter, x: 322.5, y: 0)],
            footer: .init(frame: .init(x: 20, y: 1300, width: 600, height: 80), font: .init(maxSize: 30, minSize: 20, weight: .regular), lineHeight: 1.1, maxLines: 1)
        )
        let data = try layout.encodedJSON()
        let loaded = try MarketingLayout.decode(from: data)
        // Tall image (1:2) at full width covers 1290x2580 of the 1290x2796 output.
        let result = try await renderMarketingImage(
            layout: loaded,
            content: content(image: redPNG.base64EncodedString(), bgColor: "#FFFFFF")
        )
        #expect(result.warnings.isEmpty)
        let image = try DecodedImage(result.jpegData)
        #expect(isClose(image.pixel(x: 3, y: 3), 255, 0, 0))
        #expect(isClose(image.pixel(x: 1286, y: 2570), 255, 0, 0))
        #expect(isClose(image.pixel(x: 645, y: 2700), 255, 255, 255))
    }

    /// A 400x800 red screenshot placed by its anchor point at (x, y) on a white canvas.
    /// Each case: anchor, x, y, a pixel just inside the image corner, a pixel just outside it.
    @Test(arguments: [
        (BackgroundPosition.topLeft, 100.0, 200.0, (105, 205), (95, 205)),
        (.topRight, 1190, 200, (1185, 205), (1195, 205)),
        (.bottomRight, 1190, 2600, (1185, 2595), (1185, 2605)),
        (.bottomLeft, 100, 2600, (105, 2595), (105, 2605)),
        (.center, 645, 1398, (450, 1003), (440, 1003)), // image x 445...845, y 998...1798
        (.centerRight, 1290, 1398, (1285, 1398), (885, 1398)),
        (.topCenter, 645, 0, (645, 795), (645, 805)),
    ])
    func imageAnchorPlacesTheImage(_ input: (anchor: BackgroundPosition, x: Double, y: Double, inside: (Int, Int), outside: (Int, Int))) async throws {
        var layout = try MarketingLayout.fixture(id: 1)
        layout.images = [.init(width: 400, anchor: input.anchor, x: input.x, y: input.y)]
        let red = solidPNG(width: 400, height: 800, red: 1, green: 0, blue: 0)
        let result = try await renderMarketingImage(layout: layout, content: content(image: red.base64EncodedString(), bgColor: "#FFFFFF"))
        let image = try DecodedImage(result.jpegData)
        #expect(isClose(image.pixel(x: input.inside.0, y: input.inside.1), 255, 0, 0), "\(input.anchor.rawValue) inside")
        #expect(isClose(image.pixel(x: input.outside.0, y: input.outside.1), 255, 255, 255), "\(input.anchor.rawValue) outside")
    }

    @Test(arguments: ["\"top\"", "\"bottom\"", "\"\""])
    func oldOrEmptyImageAnchorIsRejected(_ value: String) throws {
        let json = String(decoding: try MarketingLayout.fixture(id: 1).encodedJSON(), as: UTF8.self)
            .replacingOccurrences(of: "\"top center\"", with: value)
        #expect {
            try MarketingLayout.decode(from: Data(json.utf8))
        } throws: { error in
            guard case .invalidLayout(let message) = error as? MarketingRenderError else { return false }
            return message.contains("images[0].anchor") && message.contains("\"bottom right\"")
        }
    }

    @Test func aspectWarningIsRelativeToTheLayoutCanvas() async throws {
        var square = try MarketingLayout.fixture(id: 1)
        square.canvas = .init(width: 2796, height: 2796)
        let result = try await renderMarketingImage(layout: square, content: content(width: 2000, height: 2000))
        #expect(!result.warnings.contains { if case .unusualAspectRatio = $0 { return true } else { return false } })
    }
}

// MARK: - Background image and text colors

private func bg(_ data: Data, _ position: BackgroundPosition = .topLeft, x: Double = 0, y: Double = 0) -> BackgroundImage {
    BackgroundImage(path: data.base64EncodedString(), position: position, offsetX: x, offsetY: y)
}

@Suite struct BackgroundImageTests {
    let red100 = solidPNG(width: 100, height: 100, red: 1, green: 0, blue: 0)

    /// A white 3000x4000 image (larger than the canvas, so drawn unscaled) with a 100x100
    /// red marker at the image's own anchor point for `position`.
    private func markedImage(_ position: BackgroundPosition) -> Data {
        png(width: 3000, height: 4000) { context in
            fill(context, CGRect(x: 0, y: 0, width: 3000, height: 4000), 1, 1, 1)
            let markerTop = (4000.0 - 100) * position.vertical
            let markerLeft = (3000.0 - 100) * position.horizontal
            fill(context, CGRect(x: markerLeft, y: 4000 - markerTop - 100, width: 100, height: 100), 1, 0, 0)
        }
    }

    @Test(arguments: BackgroundPosition.allCases)
    func anchorPointMatchesCanvas(_ position: BackgroundPosition) async throws {
        let result = try await renderMarketingImage(layoutId: 1, content: content(bgImage: bg(markedImage(position), position)))
        let image = try DecodedImage(result.jpegData)
        let cx = Int((1290.0 - 100) * position.horizontal) + 50
        let cy = Int((2796.0 - 100) * position.vertical) + 50
        #expect(isClose(image.pixel(x: cx, y: cy), 255, 0, 0), "marker for \(position.rawValue)")
        let probe = position == .center ? (5, 5) : (645, 1398)
        #expect(isClose(image.pixel(x: probe.0, y: probe.1), 255, 255, 255))
    }

    @Test func offsetsMoveRightAndDownRegardlessOfPosition() async throws {
        var result = try await renderMarketingImage(
            layoutId: 1, content: content(bgColor: "#000000", bgImage: bg(markedImage(.topLeft), .topLeft, x: 200, y: 300))
        )
        var image = try DecodedImage(result.jpegData)
        #expect(isClose(image.pixel(x: 250, y: 350), 255, 0, 0))
        #expect(isClose(image.pixel(x: 50, y: 50), 0, 0, 0)) // uncovered by the shift: bg_color

        result = try await renderMarketingImage(
            layoutId: 1, content: content(bgColor: "#000000", bgImage: bg(markedImage(.bottomRight), .bottomRight, x: -200, y: -300))
        )
        image = try DecodedImage(result.jpegData)
        #expect(isClose(image.pixel(x: 1040, y: 2446), 255, 0, 0))
        #expect(isClose(image.pixel(x: 1240, y: 2746), 0, 0, 0))
    }

    /// 645x1398 (half the canvas), top half blue, bottom half red: doubled to cover the
    /// canvas, so the edge lands at output y 1398 and every corner is covered.
    @Test func smallerImageIsScaledUpToCover() async throws {
        let halves = png(width: 645, height: 1398) { context in
            fill(context, CGRect(x: 0, y: 699, width: 645, height: 699), 0, 0, 1)
            fill(context, CGRect(x: 0, y: 0, width: 645, height: 699), 1, 0, 0)
        }
        let result = try await renderMarketingImage(layoutId: 1, content: content(bgColor: "#FFFFFF", bgImage: bg(halves)))
        let image = try DecodedImage(result.jpegData)
        #expect(isClose(image.pixel(x: 2, y: 2), 0, 0, 255))
        #expect(isClose(image.pixel(x: 1287, y: 1390), 0, 0, 255))
        #expect(isClose(image.pixel(x: 2, y: 1406), 255, 0, 0))
        #expect(isClose(image.pixel(x: 1287, y: 2793), 255, 0, 0))
    }

    /// 2000x1000 is wider than the canvas but too short: scaled by 2796/1000 on both axes
    /// (5592x2796), not stretched. Left half blue (image x < 1000 → output x < 2796), so with
    /// `top left` the whole canvas width stays blue; a stretch to 1290 wide would show red.
    @Test func scalingKeepsTheAspectRatio() async throws {
        let halves = png(width: 2000, height: 1000) { context in
            fill(context, CGRect(x: 0, y: 0, width: 1000, height: 1000), 0, 0, 1)
            fill(context, CGRect(x: 1000, y: 0, width: 1000, height: 1000), 1, 0, 0)
        }
        var result = try await renderMarketingImage(layoutId: 1, content: content(bgColor: "#FFFFFF", bgImage: bg(halves, .topLeft)))
        var image = try DecodedImage(result.jpegData)
        #expect(isClose(image.pixel(x: 1285, y: 10), 0, 0, 255))
        #expect(isClose(image.pixel(x: 5, y: 2790), 0, 0, 255))

        // `center`: x = (1290 - 5592) / 2 = -2151, so the edge (output 2796 - 2151) is at 645.
        result = try await renderMarketingImage(layoutId: 1, content: content(bgColor: "#FFFFFF", bgImage: bg(halves, .center)))
        image = try DecodedImage(result.jpegData)
        #expect(isClose(image.pixel(x: 636, y: 1398), 0, 0, 255))
        #expect(isClose(image.pixel(x: 654, y: 1398), 255, 0, 0))
    }

    @Test func offsetStillAppliesAfterScaling() async throws {
        let result = try await renderMarketingImage(
            layoutId: 1, content: content(bgColor: "#000000", bgImage: bg(red100, .topLeft, x: 100))
        )
        let image = try DecodedImage(result.jpegData)
        #expect(isClose(image.pixel(x: 50, y: 100), 0, 0, 0))
        #expect(isClose(image.pixel(x: 200, y: 100), 255, 0, 0))
    }

    /// 3000x4000 image, left half blue, right half red: drawn at its own size, so with
    /// `center` the blue/red edge (image x 1500) lands at output x 1500 - 855 = 645.
    @Test func largeImageIsCroppedNotScaled() async throws {
        let halves = png(width: 3000, height: 4000) { context in
            fill(context, CGRect(x: 0, y: 0, width: 1500, height: 4000), 0, 0, 1)
            fill(context, CGRect(x: 1500, y: 0, width: 1500, height: 4000), 1, 0, 0)
        }
        var result = try await renderMarketingImage(layoutId: 1, content: content(bgImage: bg(halves, .center)))
        var image = try DecodedImage(result.jpegData)
        #expect(isClose(image.pixel(x: 638, y: 1398), 0, 0, 255))
        #expect(isClose(image.pixel(x: 652, y: 1398), 255, 0, 0))

        result = try await renderMarketingImage(layoutId: 1, content: content(bgImage: bg(halves, .topLeft)))
        image = try DecodedImage(result.jpegData)
        #expect(isClose(image.pixel(x: 1285, y: 5), 0, 0, 255)) // image x 1285 < 1500: still blue

        result = try await renderMarketingImage(layoutId: 1, content: content(bgImage: bg(halves, .topRight)))
        image = try DecodedImage(result.jpegData)
        #expect(isClose(image.pixel(x: 5, y: 5), 255, 0, 0)) // image x 1715: red
    }

    @Test func emptyPositionMeansTopLeft() throws {
        let json = #"{"width":1290,"height":2796,"header":"","images":[],"footer":"","tags":[],"bg_color":"","bg_image":{"path":"","position":"","offset_x":0,"offset_y":0,"opacity":1},"bezel":{"path":""},"laurel":{"leading":"","trailing":""}}"#
        #expect(try MarketingContent.decode(from: Data(json.utf8)).bgImage.position == .topLeft)
    }

    @Test func invalidPositionIsRejected() {
        let json = #"{"width":1290,"height":2796,"header":"","images":[],"footer":"","tags":[],"bg_color":"","bg_image":{"path":"","position":"middle","offset_x":0,"offset_y":0,"opacity":1},"bezel":{"path":""},"laurel":{"leading":"","trailing":""}}"#
        #expect {
            try MarketingContent.decode(from: Data(json.utf8))
        } throws: { error in
            guard case .invalidContent(let message) = error as? MarketingRenderError else { return false }
            return message.contains("bg_image.position") && message.contains("\"center right\"")
        }
    }

    /// Red image at 50% over a blue bg_color blends to purple.
    @Test(arguments: [(0.5, (128, 0, 128)), (0.0, (0, 0, 255)), (1.0, (255, 0, 0)), (0.25, (64, 0, 191))])
    func opacityBlendsWithBackgroundColor(_ input: (opacity: Double, rgb: (Int, Int, Int))) async throws {
        let red = solidPNG(width: 1290, height: 2796, red: 1, green: 0, blue: 0)
        var bgImage = bg(red)
        bgImage.opacity = input.opacity
        let result = try await renderMarketingImage(layoutId: 1, content: content(bgColor: "#0000FF", bgImage: bgImage))
        let image = try DecodedImage(result.jpegData)
        #expect(isClose(image.pixel(x: 645, y: 600), input.rgb.0, input.rgb.1, input.rgb.2))
    }

    @Test(arguments: [-0.1, 1.5])
    func opacityOutOfRangeThrows(_ opacity: Double) async {
        await #expect(throws: MarketingRenderError.invalidContent("bg_image.opacity must be between 0 and 1, got \(opacity)")) {
            try await renderMarketingImage(layoutId: 1, content: content(bgImage: BackgroundImage(opacity: opacity)))
        }
    }

    @Test func missingOpacityKeyIsRejected() {
        let json = #"{"width":1290,"height":2796,"header":"","images":[],"footer":"","tags":[],"bg_color":"","bg_image":{"path":"","position":"","offset_x":0,"offset_y":0},"bezel":{"path":""},"laurel":{"leading":"","trailing":""}}"#
        #expect(throws: MarketingRenderError.invalidContent("missing key \"bg_image.opacity\" (all keys must be present, use \"\" or [] for empty values)")) {
            try MarketingContent.decode(from: Data(json.utf8))
        }
    }

    /// A black image at low opacity over white stays light, so text stays dark; at full opacity it turns white.
    @Test func textColorFollowsTheBlendedPixels() async throws {
        let black = solidPNG(width: 1290, height: 2796, red: 0, green: 0, blue: 0)
        var faint = bg(black)
        faint.opacity = 0.2
        var result = try await renderMarketingImage(layoutId: 1, content: content(header: "Hello", bgColor: "#FFFFFF", bgImage: faint))
        #expect(result.textColors["header"] == .darkText)
        result = try await renderMarketingImage(layoutId: 1, content: content(header: "Hello", bgColor: "#FFFFFF", bgImage: bg(black)))
        #expect(result.textColors["header"] == .white)
    }

    @Test func missingBackgroundImageThrows() async {
        await #expect(throws: MarketingRenderError.imageNotFound("no/such/bg.png")) {
            try await renderMarketingImage(layoutId: 1, content: content(bgImage: BackgroundImage(path: "no/such/bg.png")))
        }
    }
}

@Suite struct TextColorTests {
    let texts = (header: "The only writing app you'll need.", footer: "Edit and proofread.", tags: ["Editors' Choice"])

    @Test(arguments: [("#EEF3E2", RGBColor.darkText), ("#1B1B3A", RGBColor.white), ("#FFE8C2", RGBColor.darkText)])
    func solidBackgroundMatchesThePreviousRule(_ input: (hex: String, expected: RGBColor)) async throws {
        let result = try await renderMarketingImage(
            layoutId: 1, content: content(header: texts.header, footer: texts.footer, tags: texts.tags, bgColor: input.hex)
        )
        #expect(result.textColors == ["header": input.expected, "tags": input.expected, "footer": input.expected])
        #expect(result.warnings.isEmpty)
    }

    /// Canvas-sized image, black top half and white bottom half: header and tags sit on black, footer on white.
    @Test func eachFieldGetsItsOwnColor() async throws {
        let blackTop = png(width: 1290, height: 2796) { context in
            fill(context, CGRect(x: 0, y: 1398, width: 1290, height: 1398), 0, 0, 0)
            fill(context, CGRect(x: 0, y: 0, width: 1290, height: 1398), 1, 1, 1)
        }
        let result = try await renderMarketingImage(
            layoutId: 1,
            content: content(header: texts.header, footer: texts.footer, tags: texts.tags, bgColor: "#FFFFFF", bgImage: bg(blackTop))
        )
        #expect(result.textColors == ["header": .white, "tags": .white, "footer": .darkText])
    }

    /// Layout 1 footer is drawn over the screenshot: on a dark background with a white
    /// screenshot, the footer must turn dark while the header stays white.
    @Test func textOverTheScreenshotUsesTheScreenshotPixels() async throws {
        let white = solidPNG(width: 1179, height: 2556, red: 1, green: 1, blue: 1)
        let result = try await renderMarketingImage(
            layoutId: 1,
            content: content(header: texts.header, image: white.base64EncodedString(), footer: texts.footer, bgColor: "#1B1B3A")
        )
        #expect(result.textColors["header"] == .white)
        #expect(result.textColors["footer"] == .darkText)
    }

    @Test func fixedTextColorOverridesEveryField() async throws {
        let blackTop = solidPNG(width: 1290, height: 1398, red: 0, green: 0, blue: 0)
        let result = try await renderMarketingImage(
            layoutId: 1,
            content: content(header: texts.header, footer: texts.footer, tags: texts.tags, bgColor: "#FFFFFF", bgImage: bg(blackTop)),
            options: RenderOptions(textColor: "#FF0000")
        )
        let red = try RGBColor(hex: "#FF0000")
        #expect(result.textColors == ["header": red, "tags": red, "footer": red])
    }

    @Test func onlyDrawnFieldsGetAColor() async throws {
        let result = try await renderMarketingImage(layoutId: 2, content: content(footer: "Only footer"))
        #expect(result.textColors.keys.sorted() == ["footer"])
    }

    /// Black and white stripes behind the header: neither color is readable everywhere.
    @Test func busyBackgroundWarnsAboutLowContrast() async throws {
        let stripes = png(width: 1290, height: 700) { context in
            fill(context, CGRect(x: 0, y: 0, width: 1290, height: 700), 1, 1, 1)
            for x in stride(from: 0, to: 1290, by: 40) {
                fill(context, CGRect(x: x, y: 0, width: 20, height: 700), 0, 0, 0)
            }
        }
        let result = try await renderMarketingImage(
            layoutId: 1, content: content(header: texts.header, bgColor: "#FFFFFF", bgImage: bg(stripes))
        )
        #expect(result.warnings.contains { if case .lowContrast(field: "header", _) = $0 { return true } else { return false } })
    }
}

// MARK: - Bezel

@Suite struct BezelTests {
    /// 200x400 bezel: 5 px transparent margin, then a 20 px mid-gray frame at 60% opacity,
    /// then a transparent 150x350 screen at x 25...175, y 25...375.
    static let bezelPNG = alphaPNG(width: 200, height: 400) { context in
        context.setFillColor(TestColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 0.6))
        context.fill(CGRect(x: 5, y: 5, width: 190, height: 390))
        context.clear(CGRect(x: 25, y: 25, width: 150, height: 350))
    }

    /// Image slot 400 px wide with its top at y 500, on the 1290x2796 reference canvas.
    /// Bezel scale = 400 / 150 = 2.667: screen x 445...845, y 500...1433.3 (center 645, 966.7);
    /// frame x 391.7...445 and 845...898.3; transparent margin x 378.3...391.7 and 898.3...911.7;
    /// top frame y 446.7...500, top margin y 433.3...446.7; bottom frame y 1433.3...1486.7.
    static let layout: MarketingLayout = {
        var layout = try! MarketingLayout.fixture(id: 1)
        layout.images = [.init(width: 400, anchor: .topCenter, x: 645, y: 500)]
        return layout
    }()

    let bezel = PhoneBezel(path: BezelTests.bezelPNG.base64EncodedString())

    private func render(screenshot: Data?) async throws -> DecodedImage {
        let result = try await renderMarketingImage(
            layout: Self.layout,
            content: content(image: screenshot?.base64EncodedString() ?? "", bgColor: "#FFFFFF", bezel: bezel)
        )
        return try DecodedImage(result.jpegData)
    }

    @Test func detectsTheScreenArea() throws {
        let image = try ImageLoader.decode(Self.bezelPNG, from: "test")
        let geometry = try BezelGeometry.analyze(image, source: "test")
        #expect(geometry.screen == CGRect(x: 25, y: 25, width: 150, height: 350))
    }

    /// A square screenshot is scaled to cover the tall screen (933 px wide), but nothing of
    /// it may show under the semi-transparent frame or outside the bezel.
    @Test func wideScreenshotCoversTheScreenAndIsClippedToIt() async throws {
        let image = try await render(screenshot: solidPNG(width: 1000, height: 1000, red: 1, green: 0, blue: 0))
        #expect(isClose(image.pixel(x: 645, y: 966), 255, 0, 0))   // screen center
        #expect(isClose(image.pixel(x: 450, y: 505), 255, 0, 0))   // screen top-left corner
        #expect(isClose(image.pixel(x: 840, y: 1428), 255, 0, 0))  // screen bottom-right corner
        // Frame: 60% gray over white, no red behind it.
        let frame = image.pixel(x: 420, y: 966)
        #expect(isClose(frame, 179, 179, 179, tolerance: 8), "frame pixel \(frame)")
        #expect(isClose(image.pixel(x: 385, y: 966), 255, 255, 255)) // bezel margin
        #expect(isClose(image.pixel(x: 300, y: 966), 255, 255, 255)) // outside the phone
    }

    /// A tall screenshot is scaled to the screen width and overflows vertically: clipped at the top and bottom frame.
    @Test func tallScreenshotIsClippedAtTopAndBottom() async throws {
        let image = try await render(screenshot: solidPNG(width: 100, height: 1000, red: 1, green: 0, blue: 0))
        #expect(isClose(image.pixel(x: 645, y: 505), 255, 0, 0))
        #expect(isClose(image.pixel(x: 645, y: 470), 179, 179, 179, tolerance: 8)) // top frame
        #expect(isClose(image.pixel(x: 645, y: 440), 255, 255, 255))               // top margin
        #expect(isClose(image.pixel(x: 645, y: 1460), 179, 179, 179, tolerance: 8)) // bottom frame
        #expect(isClose(image.pixel(x: 645, y: 1520), 255, 255, 255))
    }

    /// The phone's position comes from the bezel's screen, not the screenshot: two very
    /// different screenshots put the frame at the same place.
    @Test func phonePositionDoesNotDependOnTheScreenshot() async throws {
        for screenshot in [solidPNG(width: 1000, height: 300, red: 1, green: 0, blue: 0), solidPNG(width: 300, height: 1000, red: 1, green: 0, blue: 0)] {
            let image = try await render(screenshot: screenshot)
            #expect(isClose(image.pixel(x: 420, y: 966), 179, 179, 179, tolerance: 8))
            #expect(isClose(image.pixel(x: 645, y: 966), 255, 0, 0))
        }
    }

    /// The bezel turns together with the screenshot: 90° around the screen's... frame center
    /// (645, 966.7) moves the left frame edge (x ~420) to the top (y ~741).
    @Test func bezelRotatesWithTheScreenshot() async throws {
        var layout = Self.layout
        layout.images[0].rotation = .init(anchor: .center, degree: 90)
        let red = solidPNG(width: 300, height: 700, red: 1, green: 0, blue: 0)
        let result = try await renderMarketingImage(
            layout: layout, content: content(image: red.base64EncodedString(), bgColor: "#FFFFFF", bezel: bezel)
        )
        let image = try DecodedImage(result.jpegData)
        #expect(isClose(image.pixel(x: 645, y: 966), 255, 0, 0))
        #expect(isClose(image.pixel(x: 645, y: 741), 179, 179, 179, tolerance: 8))
        #expect(isClose(image.pixel(x: 420, y: 966), 255, 0, 0)) // was the left frame, now inside the turned screen
    }

    /// An image with an empty path leaves its slot blank: no screenshot and no frame.
    @Test func emptyImagePathLeavesTheSlotBlank() async throws {
        let image = try await render(screenshot: nil)
        #expect(isClose(image.pixel(x: 645, y: 966), 255, 255, 255))
        #expect(isClose(image.pixel(x: 420, y: 966), 255, 255, 255))
    }

    /// With a bezel, opacity fades screenshot and frame together: the frame does not
    /// show the screenshot through it, and both blend with the white background.
    @Test func bezelOpacityFadesTheWholePhone() async throws {
        let red = solidPNG(width: 300, height: 700, red: 1, green: 0, blue: 0)
        let result = try await renderMarketingImage(
            layout: Self.layout,
            content: content(images: [ScreenshotImage(path: red.base64EncodedString(), opacity: 0.5)], bgColor: "#FFFFFF", bezel: bezel)
        )
        let image = try DecodedImage(result.jpegData)
        #expect(isClose(image.pixel(x: 645, y: 966), 255, 128, 128)) // red screen at 50%
        #expect(isClose(image.pixel(x: 420, y: 966), 217, 217, 217, tolerance: 8)) // gray frame (179) at 50%
    }

    @Test func withoutBezelTheScreenshotIsUnchanged() async throws {
        let result = try await renderMarketingImage(
            layout: Self.layout,
            content: content(image: solidPNG(width: 100, height: 200, red: 1, green: 0, blue: 0).base64EncodedString(), bgColor: "#FFFFFF")
        )
        let image = try DecodedImage(result.jpegData)
        #expect(isClose(image.pixel(x: 450, y: 505), 255, 0, 0)) // slot x 445...845, from y 500, 800 tall
        #expect(isClose(image.pixel(x: 440, y: 900), 255, 255, 255))
    }

    @Test(arguments: [
        ("opaque", alphaPNG(width: 100, height: 200) { $0.setFillColor(TestColor(gray: 0, alpha: 1)); $0.fill(CGRect(x: 0, y: 0, width: 100, height: 200)) }),
        ("transparent", alphaPNG(width: 100, height: 200) { _ in }),
        ("open frame", alphaPNG(width: 100, height: 200) { $0.setFillColor(TestColor(gray: 0, alpha: 1)); $0.fill(CGRect(x: 0, y: 0, width: 10, height: 200)) }),
    ])
    func bezelWithoutAnEnclosedScreenThrows(_ input: (name: String, png: Data)) async {
        let path = input.png.base64EncodedString()
        await #expect(throws: MarketingRenderError.bezelScreenNotFound(path), "\(input.name)") {
            try await renderMarketingImage(layoutId: 1, content: content(bezel: PhoneBezel(path: path)))
        }
    }

    @Test func missingBezelKeyIsRejected() {
        let json = #"{"width":1290,"height":2796,"header":"","images":[],"footer":"","tags":[],"bg_color":"","bg_image":{"path":"","position":"","offset_x":0,"offset_y":0,"opacity":1},"laurel":{"leading":"","trailing":""}}"#
        #expect(throws: MarketingRenderError.invalidContent("missing key \"bezel\" (all keys must be present, use \"\" or [] for empty values)")) {
            try MarketingContent.decode(from: Data(json.utf8))
        }
    }
}

// MARK: - Multiple images

@Suite struct MultipleImageTests {
    /// Two 300 px wide slots on the reference canvas: slot 0 top-left at (100, 1000),
    /// slot 1 top-right at (1190, 1000). Images are 300x600.
    static let layout: MarketingLayout = {
        var layout = try! MarketingLayout.fixture(id: 1)
        layout.images = [
            .init(width: 300, anchor: .topLeft, x: 100, y: 1000),
            .init(width: 300, anchor: .topRight, x: 1190, y: 1000),
        ]
        return layout
    }()

    let red = solidPNG(width: 300, height: 600, red: 1, green: 0, blue: 0).base64EncodedString()
    let blue = solidPNG(width: 300, height: 600, red: 0, green: 0, blue: 1).base64EncodedString()

    fileprivate func render(_ images: [ScreenshotImage]) async throws -> (DecodedImage, [RenderWarning]) {
        let result = try await renderMarketingImage(layout: Self.layout, content: content(images: images, bgColor: "#FFFFFF"))
        return (try DecodedImage(result.jpegData), result.warnings)
    }

    @Test func imagesGoToTheSlotWithTheSameIndex() async throws {
        let (image, warnings) = try await render([ScreenshotImage(path: red), ScreenshotImage(path: blue)])
        #expect(warnings.isEmpty)
        #expect(isClose(image.pixel(x: 105, y: 1005), 255, 0, 0))   // slot 0: x 100...400
        #expect(isClose(image.pixel(x: 1185, y: 1005), 0, 0, 255))  // slot 1: x 890...1190
        #expect(isClose(image.pixel(x: 645, y: 1005), 255, 255, 255))
    }

    @Test func emptyPathLeavesOnlyItsSlotBlank() async throws {
        let (image, _) = try await render([ScreenshotImage(path: ""), ScreenshotImage(path: blue)])
        #expect(isClose(image.pixel(x: 105, y: 1005), 255, 255, 255))
        #expect(isClose(image.pixel(x: 1185, y: 1005), 0, 0, 255))
    }

    @Test func offsetsShiftFromTheLayoutPosition() async throws {
        let (image, _) = try await render([ScreenshotImage(path: red, offsetX: 50, offsetY: -100)])
        // Slot 0 moves to x 150...450, y 900...1500.
        #expect(isClose(image.pixel(x: 155, y: 905), 255, 0, 0))
        #expect(isClose(image.pixel(x: 145, y: 905), 255, 255, 255))
        #expect(isClose(image.pixel(x: 155, y: 895), 255, 255, 255))
        #expect(isClose(image.pixel(x: 445, y: 1495), 255, 0, 0))
    }

    @Test func laterImagesAreDrawnOnTop() async throws {
        // Slot 1 shifted left by 600 overlaps slot 0 at x 290...400.
        let (image, _) = try await render([ScreenshotImage(path: red), ScreenshotImage(path: blue, offsetX: -600)])
        #expect(isClose(image.pixel(x: 350, y: 1005), 0, 0, 255))
        #expect(isClose(image.pixel(x: 250, y: 1005), 255, 0, 0))
    }

    @Test(arguments: [(0.5, (255, 128, 128)), (0.0, (255, 255, 255))])
    func opacityBlendsWithWhatIsBehind(_ input: (opacity: Double, rgb: (Int, Int, Int))) async throws {
        let (image, _) = try await render([ScreenshotImage(path: red, opacity: input.opacity)])
        #expect(isClose(image.pixel(x: 105, y: 1005), input.rgb.0, input.rgb.1, input.rgb.2))
    }

    @Test func extraImagesAreDroppedWithAWarning() async throws {
        let (image, warnings) = try await render([ScreenshotImage(path: red), ScreenshotImage(path: blue), ScreenshotImage(path: "no/such/file.png")])
        #expect(warnings == [.imagesDropped(slots: 2, total: 3)])
        #expect(isClose(image.pixel(x: 1185, y: 1005), 0, 0, 255))
    }

    @Test func noImagesLeavesEverySlotBlank() async throws {
        let (image, warnings) = try await render([])
        #expect(warnings.isEmpty)
        #expect(isClose(image.pixel(x: 105, y: 1005), 255, 255, 255))
    }

    @Test(arguments: [-0.1, 1.5])
    func opacityOutOfRangeThrows(_ opacity: Double) async {
        await #expect(throws: MarketingRenderError.invalidContent("images[1].opacity must be between 0 and 1, got \(opacity)")) {
            try await render([ScreenshotImage(path: red), ScreenshotImage(path: blue, opacity: opacity)])
        }
    }

    @Test func layoutWithoutImageSlotsIsValid() async throws {
        var layout = try MarketingLayout.fixture(id: 1)
        layout.images = []
        let decoded = try MarketingLayout.decode(from: layout.encodedJSON())
        #expect(decoded.images.isEmpty)
        let result = try await renderMarketingImage(layout: decoded, content: content(images: [ScreenshotImage(path: red)]))
        #expect(result.warnings == [.imagesDropped(slots: 0, total: 1)])
    }

    /// One 300x600 red image, top-left corner at (100, 1000), turned by `degree` around `anchor`.
    fileprivate func rotated(_ anchor: BackgroundPosition, _ degree: Int) async throws -> DecodedImage {
        var layout = try MarketingLayout.fixture(id: 1)
        layout.images = [.init(width: 300, anchor: .topLeft, x: 100, y: 1000, rotation: .init(anchor: anchor, degree: degree))]
        let result = try await renderMarketingImage(layout: layout, content: content(images: [ScreenshotImage(path: red)], bgColor: "#FFFFFF"))
        return try DecodedImage(result.jpegData)
    }

    @Test func rotatesClockwiseAroundTheAnchor() async throws {
        // 90° clockwise around the top-left corner (100, 1000): the image now covers x -500...100, y 1000...1300.
        let image = try await rotated(.topLeft, 90)
        #expect(isClose(image.pixel(x: 50, y: 1100), 255, 0, 0))
        #expect(isClose(image.pixel(x: 150, y: 1100), 255, 255, 255))
        #expect(isClose(image.pixel(x: 50, y: 1350), 255, 255, 255))
    }

    @Test func negativeDegreeTurnsCounterClockwise() async throws {
        // -90° around the top-left corner: x 100...700, y 700...1000.
        let image = try await rotated(.topLeft, -90)
        #expect(isClose(image.pixel(x: 650, y: 750), 255, 0, 0))
        #expect(isClose(image.pixel(x: 150, y: 1100), 255, 255, 255))
    }

    @Test func rotatesAroundTheCenter() async throws {
        // 90° around the center (250, 1300): 600x300, x -50...550, y 1150...1450.
        let image = try await rotated(.center, 90)
        #expect(isClose(image.pixel(x: 500, y: 1200), 255, 0, 0))
        #expect(isClose(image.pixel(x: 250, y: 1100), 255, 255, 255))
        // A full turn changes nothing.
        let full = try await rotated(.center, 360)
        #expect(isClose(full.pixel(x: 105, y: 1005), 255, 0, 0))
        #expect(isClose(full.pixel(x: 500, y: 1200), 255, 255, 255))
    }

    @Test(arguments: [361, -400])
    func rotationOutOfRangeIsRejected(_ degree: Int) throws {
        var layout = try MarketingLayout.fixture(id: 1)
        layout.images[0].rotation.degree = degree
        #expect(throws: MarketingRenderError.invalidLayout("images[0].rotation.degree must be between -360 and 360")) {
            try layout.validate()
        }
    }

    @Test func rotationDegreeMustBeAnInteger() throws {
        let json = String(decoding: try MarketingLayout.fixture(id: 1).encodedJSON(), as: UTF8.self)
            .replacingOccurrences(of: "\"degree\": 0", with: "\"degree\": 12.5")
        #expect {
            try MarketingLayout.decode(from: Data(json.utf8))
        } throws: { error in
            guard case .invalidLayout(let message) = error as? MarketingRenderError else { return false }
            return message.contains("images[0].rotation.degree")
        }
    }

    @Test func decodesImagesFromJSON() throws {
        let json = #"{"width":1290,"height":2796,"header":"","images":[{"path":"a.png","offset_x":-10,"offset_y":20.5,"opacity":0.5}],"footer":"","tags":[],"bg_color":"","bg_image":{"path":"","position":"","offset_x":0,"offset_y":0,"opacity":1},"bezel":{"path":""},"laurel":{"leading":"","trailing":""}}"#
        let decoded = try MarketingContent.decode(from: Data(json.utf8))
        #expect(decoded.images == [ScreenshotImage(path: "a.png", offsetX: -10, offsetY: 20.5, opacity: 0.5)])
    }

    @Test func missingImageKeyNamesTheIndex() {
        let json = #"{"width":1290,"height":2796,"header":"","images":[{"path":"a.png","offset_x":0,"offset_y":0}],"footer":"","tags":[],"bg_color":"","bg_image":{"path":"","position":"","offset_x":0,"offset_y":0,"opacity":1},"bezel":{"path":""},"laurel":{"leading":"","trailing":""}}"#
        #expect(throws: MarketingRenderError.invalidContent("missing key \"images[0].opacity\" (all keys must be present, use \"\" or [] for empty values)")) {
            try MarketingContent.decode(from: Data(json.utf8))
        }
    }
}

// MARK: - Tag badges

@Suite struct TagBadgeTests {
    let fonts = testFonts

    func badge(_ text: String, style: TagStyle = .plain, maxLines: Int, maxHeight: Double = 500) throws -> TagBadge {
        try #require(TagBadge.measure(
            text: text, style: style, maxLines: maxLines, maxHeight: maxHeight,
            fontSize: 40, weight: .semibold, fonts: fonts, laurel: nil, rightToLeft: false
        ))
    }

    @Test func textIsSplitIntoBalancedLines() throws {
        let one = try badge("Apple Design Award", maxLines: 1)
        let two = try badge("Apple Design Award", maxLines: 2)
        #expect(one.lines.count == 1)
        #expect(two.lines.count == 2)
        #expect(two.textWidth < one.textWidth * 0.75)
        // Balanced: the narrowest split, not "Apple" + "Design Award" or a greedy fill.
        let longest = try badge("Design Award", maxLines: 1).textWidth
        #expect(two.textWidth <= longest + 1)
    }

    @Test func wordsAreNeverBroken() throws {
        let result = try badge("Unbelievable", maxLines: 3)
        #expect(result.lines.count == 1)
    }

    @Test func newlineForcesABreak() throws {
        let result = try badge("4.5\n★★★★★", maxLines: 2)
        #expect(result.lines.count == 2)
        // More forced breaks than allowed lines: the rest joins the last line.
        let joined = try badge("One\nTwo\nThree", maxLines: 2)
        #expect(joined.lines.count == 2)
    }

    @Test func textShrinksToTheSlotHeight() throws {
        let result = try badge("Apple Design Award", maxLines: 2, maxHeight: 40)
        #expect(result.textHeight <= 40)
    }

    @Test func tagsUseLayoutDefaultsUnlessSet() throws {
        let tags = [
            Tag(text: "Default"),
            Tag(text: "Plain", style: .plain),
            Tag(text: "Three lines", maxLines: 3),
            Tag(text: "   "),
        ]
        let layout1 = try PreparedRender(layout: try .fixture(id: 1), content: content(tagObjects: tags), options: RenderOptions())
        #expect(layout1.tags.map(\.style) == [.laurel, .plain, .laurel])
        #expect(layout1.tags.map(\.maxLines) == [2, 2, 3])
        let layout3 = try PreparedRender(layout: try .fixture(id: 3), content: content(tagObjects: tags), options: RenderOptions())
        #expect(layout3.tags.map(\.style) == [.plain, .plain, .plain])
        #expect(layout3.tags.map(\.maxLines) == [1, 1, 3])
    }

    @Test func laurelTagsNeedBothBranchImages() async {
        let message = "some tags use the laurel style but laurel.trailing is empty"
        await #expect(throws: MarketingRenderError.invalidContent(message)) {
            try await renderMarketingImage(layoutId: 1, content: content(tags: ["Award"], laurel: LaurelImages(leading: "a.png")))
        }
    }

    @Test func plainTagsDoNotNeedLaurels() async throws {
        let result = try await renderMarketingImage(layoutId: 3, content: content(tags: ["4.5"], laurel: LaurelImages()))
        #expect(result.warnings.isEmpty)
        // An explicit plain style also works on a laurel layout.
        _ = try await renderMarketingImage(
            layoutId: 1, content: content(tagObjects: [Tag(text: "Plain", style: .plain)], laurel: LaurelImages())
        )
    }

    @Test func negativeMaxLinesIsRejected() async {
        await #expect(throws: MarketingRenderError.invalidContent("tags[1].max_lines must not be negative (0 = layout default)")) {
            try await renderMarketingImage(layoutId: 1, content: content(tagObjects: [Tag(text: "A"), Tag(text: "B", maxLines: -1)]))
        }
    }

    @Test func invalidStyleIsRejected() {
        let json = #"{"width":1290,"height":2796,"header":"","images":[],"footer":"","tags":[{"text":"A","style":"wreath","max_lines":0}],"bg_color":"","bg_image":{"path":"","position":"","offset_x":0,"offset_y":0,"opacity":1},"bezel":{"path":""},"laurel":{"leading":"","trailing":""}}"#
        #expect {
            try MarketingContent.decode(from: Data(json.utf8))
        } throws: { error in
            guard case .invalidContent(let message) = error as? MarketingRenderError else { return false }
            return message.contains("tags") && message.contains("\"laurel\"")
        }
    }

    @Test func oldStringTagsAreRejected() {
        let json = #"{"width":1290,"height":2796,"header":"","images":[],"footer":"","tags":["A"],"bg_color":"","bg_image":{"path":"","position":"","offset_x":0,"offset_y":0,"opacity":1},"bezel":{"path":""},"laurel":{"leading":"","trailing":""}}"#
        #expect(throws: MarketingRenderError.self) { try MarketingContent.decode(from: Data(json.utf8)) }
    }

    /// Transparent side margins of a branch PNG are cut off; the height stays.
    @Test func laurelSideMarginsAreTrimmed() throws {
        let png = alphaPNG(width: 100, height: 80) { context in
            context.setFillColor(TestColor(gray: 0, alpha: 1))
            context.fill(CGRect(x: 30, y: 20, width: 25, height: 40))
        }
        let image = try ImageLoader.decode(png, from: "test")
        let art = LaurelArt(leading: image, trailing: image)
        #expect(art.leading.width == 25)
        #expect(art.leading.height == 80)
        #expect(art.tinted(.white).leading.width == 25)
    }

    /// Layout 3 tags slot: x 116, y 2502–2642. A laurel tag with --text-color red draws red branches
    /// at the left edge of the badge; a plain tag starts with text there instead.
    @Test func laurelsAreTintedWithTheTextColor() async throws {
        let red = try RGBColor(hex: "#FF0000")
        let result = try await renderMarketingImage(
            layoutId: 3,
            content: content(tagObjects: [Tag(text: "Award", style: .laurel)], bgColor: "#FFFFFF"),
            options: RenderOptions(textColor: "#FF0000")
        )
        let image = try DecodedImage(result.jpegData)
        // The branch is an ellipse 56 px wide (140 px tall slot): its center column is red.
        var redPixels = 0
        for y in stride(from: 2530, to: 2615, by: 5) where isClose(image.pixel(x: 144, y: y), 255, 0, 0, tolerance: 30) {
            redPixels += 1
        }
        #expect(redPixels > 10)
        #expect(result.textColors["tags"] == red)
    }
}

// MARK: - Test layouts (1290x2796 canvas)

// Fixed layouts for the tests, independent of the example files in docs/public/marketing/.

extension MarketingLayout {
    static let fixtures: [Int: MarketingLayout] = [1: layout1, 2: layout2, 3: layout3]
    static let fixtureIDs = [1, 2, 3]

    static func fixture(id: Int) throws -> MarketingLayout {
        try #require(fixtures[id])
    }

    private static let referenceCanvas = Size(width: 1290, height: 2796)

    /// Big headline on top, tags below it, screenshot bleeding off the bottom edge.
    /// The footer is expected to be empty most of the time; when filled it is drawn over the screenshot.
    static let layout1 = MarketingLayout(
        canvas: referenceCanvas,
        header: TextSlot(
            frame: Frame(x: 116, y: 154, width: 1058, height: 475),
            font: .init(maxSize: 148, minSize: 71, weight: .heavy), lineHeight: 1.0, maxLines: 8
        ),
        tags: TagSlot(
            frame: Frame(x: 116, y: 727, width: 1058, height: 140),
            font: .init(size: 37, weight: .semibold), style: .laurel, maxLines: 2, minGap: 45, distribution: .spaceBetween
        ),
        images: [ImageSlot(width: 1032, anchor: .topCenter, x: 645, y: 979)],
        footer: TextSlot(
            frame: Frame(x: 116, y: 2488, width: 1058, height: 252),
            font: .init(maxSize: 77, minSize: 45, weight: .heavy), lineHeight: 1.05, maxLines: 3
        )
    )

    /// Smaller headline on top, tags below it, screenshot bleeding off the bottom edge.
    /// The footer is drawn over the screenshot when filled.
    static let layout2 = MarketingLayout(
        canvas: referenceCanvas,
        header: TextSlot(
            frame: Frame(x: 116, y: 168, width: 1058, height: 336),
            font: .init(maxSize: 80, minSize: 52, weight: .heavy), lineHeight: 1.08, maxLines: 3
        ),
        tags: TagSlot(
            frame: Frame(x: 116, y: 545, width: 1058, height: 126),
            font: .init(size: 37, weight: .semibold), style: .laurel, maxLines: 2, minGap: 45, distribution: .spaceBetween
        ),
        images: [ImageSlot(width: 1032, anchor: .topCenter, x: 645, y: 727)],
        footer: TextSlot(
            frame: Frame(x: 116, y: 2488, width: 1058, height: 252),
            font: .init(maxSize: 77, minSize: 45, weight: .heavy), lineHeight: 1.05, maxLines: 3
        )
    )

    /// Screenshot bleeding off the top edge, footer text and tags below it.
    /// The header is drawn over the screenshot when filled.
    static let layout3 = MarketingLayout(
        canvas: referenceCanvas,
        header: TextSlot(
            frame: Frame(x: 116, y: 84, width: 1058, height: 280),
            font: .init(maxSize: 80, minSize: 52, weight: .heavy), lineHeight: 1.08, maxLines: 3
        ),
        tags: TagSlot(
            frame: Frame(x: 116, y: 2502, width: 1058, height: 140),
            font: .init(size: 52, weight: .semibold), style: .plain, maxLines: 1, minGap: 77, distribution: .leading
        ),
        images: [ImageSlot(width: 1032, anchor: .bottomCenter, x: 645, y: 1845)],
        footer: TextSlot(
            frame: Frame(x: 116, y: 2013, width: 1058, height: 391),
            font: .init(maxSize: 80, minSize: 52, weight: .heavy), lineHeight: 1.08, maxLines: 3
        )
    )
}
