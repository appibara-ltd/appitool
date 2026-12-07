import Foundation
import Testing
@testable import MarketingRenderer

// Optional content keys, styled text spans, text alignment, per-image bezels, rounded
// corners and drop shadows.

/// A layout with one 400 px wide image slot at (645, 500), top center, on a 1290x2796 canvas.
private func layout(
    alignment: TextAlignment = .leading, distribution: MarketingLayout.TagSlot.Distribution = .leading,
    shadow: MarketingLayout.ImageSlot.Shadow = .init(), weight: FontWeight = .regular
) -> MarketingLayout {
    MarketingLayout(
        canvas: .init(width: 1290, height: 2796),
        header: .init(
            frame: .init(x: 100, y: 100, width: 1090, height: 300),
            font: .init(maxSize: 120, minSize: 60, weight: weight), lineHeight: 1.1, maxLines: 2, alignment: alignment
        ),
        tags: .init(frame: .init(x: 100, y: 2400, width: 1090, height: 120), font: .init(size: 60, weight: .bold), minGap: 40, distribution: distribution),
        images: [.init(width: 400, anchor: .topCenter, x: 645, y: 500, shadow: shadow)],
        footer: .init(frame: .init(x: 100, y: 2600, width: 1090, height: 150), font: .init(maxSize: 60, minSize: 40, weight: .regular), lineHeight: 1.1, maxLines: 2)
    )
}

private func render(_ layout: MarketingLayout, _ content: MarketingContent, textColor: String? = "#000000") async throws -> (RenderResult, DecodedImage) {
    var content = content
    content.width = 1290
    content.height = 2796
    if content.bgColor.isEmpty { content.bgColor = "#FFFFFF" }
    let result = try await renderMarketingImage(
        layout: layout, content: content, options: RenderOptions(font: TestFont.roboto.path, textColor: textColor)
    )
    return (result, try DecodedImage(result.imageData))
}

/// Pixels in rows `y0..<y1` matching `test`, counted per column half (left/right of x = 645).
private func count(_ image: DecodedImage, rows: Range<Int>, where test: ((r: Int, g: Int, b: Int)) -> Bool) -> (left: Int, right: Int) {
    var left = 0, right = 0
    for y in stride(from: rows.lowerBound, to: rows.upperBound, by: 2) {
        for x in stride(from: 0, to: image.width, by: 2) where test(image.pixel(x: x, y: y)) {
            if x < 645 { left += 1 } else { right += 1 }
        }
    }
    return (left, right)
}

private func isDark(_ p: (r: Int, g: Int, b: Int)) -> Bool { p.r + p.g + p.b < 300 }

private let redSquare = solidPNG(width: 400, height: 400, red: 1, green: 0, blue: 0).base64EncodedString()

// MARK: - Optional keys

@Suite struct OptionalContentKeysTests {
    @Test func onlyWidthAndHeightAreRequired() throws {
        let content = try MarketingContent.decode(from: Data(#"{"width": 1290, "height": 2796}"#.utf8))
        #expect(content == MarketingContent(width: 1290, height: 2796))
    }

    @Test func nestedKeysFallBackToDefaults() throws {
        let json = #"{"width":1290,"height":2796,"header":"Hi","images":[{"path":"a.png"}],"tags":[{"text":"T"}],"bg_image":{"path":"bg.png"},"bezel":{},"laurel":{"leading":"l.png"}}"#
        let content = try MarketingContent.decode(from: Data(json.utf8))
        #expect(content.images == [ScreenshotImage(path: "a.png")])
        #expect(content.tags == [MarketingRenderer.Tag(text: "T")])
        #expect(content.bgImage == BackgroundImage(path: "bg.png"))
        #expect(content.bezel == PhoneBezel())
        #expect(content.laurel == LaurelImages(leading: "l.png"))
    }

    @Test func templateStillWritesEveryKey() throws {
        var content = MarketingContent.emptyTemplate
        content.images = [ScreenshotImage(path: "a.png")]
        let object = try JSONSerialization.jsonObject(with: content.encodedJSON()) as? [String: Any]
        let image = (object?["images"] as? [[String: Any]])?.first
        #expect(Set(image?.keys ?? [:].keys) == ["path", "offset_x", "offset_y", "opacity", "bezel", "corner_radius", "screen_anchor"])
    }

    @Test func layoutsWithoutTheNewKeysStillDecode() throws {
        for name in ["large-header", "small-header", "top-screenshot"] {
            let data = try Data(contentsOf: marketingExamplesRoot.appendingPathComponent("layouts/\(name).json"))
            let layout = try MarketingLayout.decode(from: data)
            #expect(layout.header.alignment == .leading)
            #expect(layout.images.allSatisfy { $0.shadow == .init() })
        }
    }
}

// MARK: - Spans

@Suite struct RichTextTests {
    @Test func decodesAStringOrSpans() throws {
        #expect(try JSONDecoder().decode(RichText.self, from: Data(#""Hello""#.utf8)) == "Hello")
        let spans = try JSONDecoder().decode(RichText.self, from: Data(##"[{"text":"CASE","weight":"black","color":"#F5C451"},{"text":"CLOSED","opacity":0.5}]"##.utf8))
        #expect(spans.spans == [TextSpan(text: "CASE", weight: .black, color: "#F5C451"), TextSpan(text: "CLOSED", opacity: 0.5)])
        #expect(spans.plainText == "CASECLOSED")
    }

    @Test func encodesUnstyledTextAsAString() throws {
        #expect(String(decoding: try JSONEncoder().encode(RichText(spans: [TextSpan(text: "a"), TextSpan(text: "b")])), as: UTF8.self) == #""ab""#)
        // Styled text is an array with only the keys that are set (key order is up to the encoder).
        let styled = try JSONSerialization.jsonObject(with: JSONEncoder().encode(RichText(spans: [TextSpan(text: "a", opacity: 0.5)]))) as? [[String: Any]]
        #expect(styled?.count == 1)
        #expect(Set(styled?.first?.keys ?? [:].keys) == ["text", "opacity"])
        #expect(styled?.first?["opacity"] as? Double == 0.5)
    }

    @Test func rejectsOtherTypesAndBadSpans() {
        #expect(throws: MarketingRenderError.self) { try MarketingContent.decode(from: Data(#"{"width":1,"height":1,"header":5}"#.utf8)) }
        #expect(throws: MarketingRenderError.invalidContent("missing key \"header[0].text\"")) {
            try MarketingContent.decode(from: Data(#"{"width":1,"height":1,"header":[{"weight":"bold"}]}"#.utf8))
        }
        #expect(throws: MarketingRenderError.self) {
            try MarketingContent.decode(from: Data(#"{"width":1,"height":1,"header":[{"text":"a","weight":"thin"}]}"#.utf8))
        }
    }

    @Test func invalidSpanValuesFailBeforeRendering() async {
        await #expect(throws: MarketingRenderError.invalidContent("header[0].opacity must be between 0 and 1, got 2.0")) {
            _ = try await render(layout(), MarketingContent(header: RichText(spans: [TextSpan(text: "a", opacity: 2)])))
        }
        await #expect(throws: MarketingRenderError.invalidContent("tags[0].text[1].color \"red\" is not a valid color. Use #RRGGBB or #RGB.")) {
            _ = try await render(layout(), MarketingContent(tags: [.init(text: RichText(spans: [TextSpan(text: "a"), TextSpan(text: "b", color: "red")]))]))
        }
    }

    @Test func stylesChangeInsideAWord() {
        let text = StyledText(RichText(spans: [TextSpan(text: "CA", weight: .black), TextSpan(text: "SE\nX y")]), weight: .regular)
        #expect(text.string == "CASE\nX y")
        #expect(text.styleIndices == [0, 0, 1, 1, 1, 1, 1, 1])
        #expect(text.styles.map(\.weight) == [.black, .regular])
        #expect(text.paragraphs().map(\.string) == ["CASE", "X y"])
        #expect(text.paragraphs()[0].styleIndices == [0, 0, 1, 1])
        #expect(text.words().map(\.string) == ["CASE", "X", "y"])
        #expect(text.weights == [.black, .regular])
    }

    @Test func noBreakSpacesKeepWordsTogether() {
        let text = StyledText("4.9\u{A0}/\u{A0}5 rating", style: TextStyle(weight: .regular, color: nil, opacity: 1))
        #expect(text.words().map(\.string) == ["4.9\u{A0}/\u{A0}5", "rating"])
        // The only break is the normal space before "rating".
        #expect(LineBreaks.opportunities(Array("4.9\u{A0}/\u{A0}5 rating")) == [8])
    }

    @Test func mixedWeightsShapeWithTheirOwnWeight() {
        let font = testFonts.font(size: 100, weight: .regular)
        let regular = TextShaper.shape("CASECLOSED", font: font, rightToLeft: false)
        let mixed = TextShaper.shape(
            StyledText(RichText(spans: [TextSpan(text: "CASE", weight: .black), TextSpan(text: "CLOSED")]), weight: .regular),
            font: font, rightToLeft: false
        )
        #expect(mixed.glyphs.count == regular.glyphs.count)
        #expect(mixed.glyphs.prefix(4).allSatisfy { $0.weight == .black })
        #expect(mixed.glyphs.suffix(6).allSatisfy { $0.weight == .regular })
        #expect(mixed.width > regular.width) // black glyphs are wider
    }

    @Test func colorChangesKeepKerning() {
        let font = testFonts.font(size: 100, weight: .regular)
        let plain = TextShaper.shape("WAVE", font: font, rightToLeft: false)
        let colored = TextShaper.shape(
            StyledText(RichText(spans: [TextSpan(text: "WA", color: "#FF0000"), TextSpan(text: "VE", opacity: 0.5)]), weight: .regular),
            font: font, rightToLeft: false
        )
        // Same positions as unstyled text (the A–V pair stays kerned); each glyph keeps its span.
        #expect(colored.width == plain.width)
        #expect(colored.glyphs.map(\.x) == plain.glyphs.map(\.x))
        #expect(colored.glyphs.map { colored.styles[$0.style].color != nil } == [true, true, false, false])
        #expect(colored.glyphs.map { colored.styles[$0.style].opacity } == [1, 1, 0.5, 0.5])
    }

    @Test func arabicStillJoinsAcrossAStyleChange() {
        let font = FontProvider(main: testFonts.faces[0], fallbacks: [try! FontFace(data: Data(contentsOf: URL(fileURLWithPath: TestFont.arabic.path)), source: "arabic")])
            .font(size: 80, weight: .regular)
        let word = "مرحبا"
        let plain = TextShaper.shape(word, font: font, rightToLeft: true)
        let split = TextShaper.shape(
            StyledText(RichText(spans: [TextSpan(text: "مر", color: "#FF0000"), TextSpan(text: "حبا")]), weight: .regular),
            font: font, rightToLeft: true
        )
        // Same glyphs (joining forms) whether or not the color changes mid-word.
        #expect(split.glyphs.map(\.glyph).sorted() == plain.glyphs.map(\.glyph).sorted())
    }

    @Test func spanColorAndOpacityAreDrawn() async throws {
        let header = RichText(spans: [
            TextSpan(text: "RED ", color: "#FF0000"),
            TextSpan(text: "HALF", color: "#000000", opacity: 0.5),
        ])
        let (result, image) = try await render(layout(), MarketingContent(header: header), textColor: nil)
        // Every span has a color: nothing is picked.
        #expect(result.textColors["header"] == nil)
        var red = 0, dark = 0, gray = 0
        for y in stride(from: 100, to: 400, by: 2) {
            for x in stride(from: 100, to: 1190, by: 2) {
                let p = image.pixel(x: x, y: y)
                if p.r > 200 && p.g < 60 && p.b < 60 { red += 1 }
                if p.r < 90 && p.g < 90 && p.b < 90 { dark += 1 }
                if abs(p.r - 128) < 20 && abs(p.g - 128) < 20 && abs(p.b - 128) < 20 { gray += 1 }
            }
        }
        #expect(red > 500)
        #expect(gray > 500)
        #expect(dark == 0) // 50% black over white never gets darker than mid gray
    }

    @Test func spansWithoutColorUseTheTextColor() async throws {
        let header = RichText(spans: [TextSpan(text: "A", color: "#FF0000"), TextSpan(text: "B")])
        let (result, _) = try await render(layout(), MarketingContent(header: header), textColor: "#00FF00")
        #expect(result.textColors["header"]?.description == "#00FF00")
    }
}

// MARK: - Alignment

@Suite struct AlignmentTests {
    @Test(arguments: [TextAlignment.leading, .center, .trailing])
    func headerFollowsAlignment(_ alignment: TextAlignment) async throws {
        let (_, image) = try await render(layout(alignment: alignment), MarketingContent(header: "Hi"))
        let ink = count(image, rows: 100..<400, where: isDark)
        switch alignment {
        case .leading: #expect(ink.left > 0 && ink.right == 0)
        case .trailing: #expect(ink.right > 0 && ink.left == 0)
        case .center: #expect(ink.left > 0 && ink.right > 0 && abs(ink.left - ink.right) < (ink.left + ink.right) / 5)
        }
    }

    @Test func rightToLeftMirrorsLeadingAndTrailing() {
        #expect(TextAlignment.leading.flush(rightToLeft: true) == 1)
        #expect(TextAlignment.trailing.flush(rightToLeft: true) == 0)
        #expect(TextAlignment.center.flush(rightToLeft: true) == 0.5)
    }

    @Test func centerDistributionCentersTags() async throws {
        let (_, image) = try await render(layout(distribution: .center), MarketingContent(tags: [.init(text: "Award", style: .plain)]))
        let ink = count(image, rows: 2400..<2520, where: isDark)
        #expect(ink.left > 0 && ink.right > 0 && abs(ink.left - ink.right) < (ink.left + ink.right) / 5)
    }
}

// MARK: - Images

@Suite struct DeviceTests {
    /// 200x400 frame: 25 px opaque gray border around a transparent screen.
    static let bezelPNG: String = alphaPNG(width: 200, height: 400) { context in
        context.setFillColor(TestColor(gray: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 400))
        context.clear(CGRect(x: 25, y: 25, width: 150, height: 350))
    }.base64EncodedString()

    @Test func bezelSourceResolution() {
        #expect(ScreenshotImage(path: "a", bezel: "").bezelSource(default: "b") == "b")
        #expect(ScreenshotImage(path: "a", bezel: " None ").bezelSource(default: "b") == nil)
        #expect(ScreenshotImage(path: "a", bezel: "c").bezelSource(default: "b") == "c")
        #expect(ScreenshotImage(path: "a", bezel: "c").bezelSource(default: "") == "c")
        #expect(ScreenshotImage(path: "a").bezelSource(default: "") == nil)
    }

    @Test func perImageBezelOverridesTheContentBezel() async throws {
        let shared = try await render(layout(), MarketingContent(images: [ScreenshotImage(path: redSquare)], bezel: PhoneBezel(path: Self.bezelPNG))).0
        let own = try await render(layout(), MarketingContent(images: [ScreenshotImage(path: redSquare, bezel: Self.bezelPNG)])).0
        #expect(own.imageData == shared.imageData)
        let none = try await render(layout(), MarketingContent(images: [ScreenshotImage(path: redSquare, bezel: "none")], bezel: PhoneBezel(path: Self.bezelPNG))).0
        let plain = try await render(layout(), MarketingContent(images: [ScreenshotImage(path: redSquare)])).0
        #expect(none.imageData == plain.imageData)
    }

    @Test func screenAnchorPicksTheVisiblePartOfTheScreenshot() async throws {
        // The screen area (400x933 at x 445..<845) cuts the left and right of the square
        // screenshot (933x933): red left half, blue right half.
        let halves = png(width: 400, height: 400) { context in
            context.setFillColor(TestColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 400))
            context.setFillColor(TestColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
            context.fill(CGRect(x: 200, y: 0, width: 200, height: 400))
        }.base64EncodedString()
        func screen(_ anchor: BackgroundPosition) async throws -> DecodedImage {
            try await render(layout(), MarketingContent(images: [ScreenshotImage(path: halves, screenAnchor: anchor)], bezel: PhoneBezel(path: Self.bezelPNG))).1
        }
        let center = try await screen(.center), left = try await screen(.centerLeft), right = try await screen(.bottomRight)
        #expect(center.pixel(x: 500, y: 900).r > 200 && center.pixel(x: 790, y: 900).b > 200)
        for x in [460, 645, 830] {
            #expect(left.pixel(x: x, y: 900).r > 200 && left.pixel(x: x, y: 900).b < 60)
            #expect(right.pixel(x: x, y: 900).b > 200 && right.pixel(x: x, y: 900).r < 60)
        }
        let decoded = try MarketingContent.decode(from: Data(#"{"width":1,"height":1,"images":[{"path":"a","screen_anchor":" Top  Center "},{"path":"b","screen_anchor":""}]}"#.utf8))
        #expect(decoded.images.map(\.screenAnchor) == [.topCenter, .center])
    }

    @Test func cornerRadiusRoundsFramelessScreenshots() async throws {
        // The screenshot covers x 445..<845, y 500..<900.
        let (_, square) = try await render(layout(), MarketingContent(images: [ScreenshotImage(path: redSquare)]))
        let (_, rounded) = try await render(layout(), MarketingContent(images: [ScreenshotImage(path: redSquare, cornerRadius: 60)]))
        for (x, y) in [(448, 503), (841, 503), (448, 896), (841, 896)] {
            #expect(square.pixel(x: x, y: y).r > 200 && square.pixel(x: x, y: y).g < 60)
            #expect(rounded.pixel(x: x, y: y).g > 200) // white background shows in the corner
        }
        #expect(rounded.pixel(x: 645, y: 700).g < 60)
        #expect(rounded.pixel(x: 445 + 60, y: 502).g < 60) // straight edge past the arc stays
    }

    @Test func shadowIsDrawnBehindTheDevice() async throws {
        let shadow = MarketingLayout.ImageSlot.Shadow(color: "#0000FF", opacity: 1, blur: 0, offsetX: 50, offsetY: 0)
        let (_, image) = try await render(layout(shadow: shadow), MarketingContent(images: [ScreenshotImage(path: redSquare)]))
        #expect(image.pixel(x: 870, y: 700).b > 200 && image.pixel(x: 870, y: 700).r < 60) // shadow right of the device
        #expect(image.pixel(x: 800, y: 700).r > 200 && image.pixel(x: 800, y: 700).b < 60) // device covers its shadow
        #expect(image.pixel(x: 920, y: 700).r > 240 && image.pixel(x: 920, y: 700).g > 240) // past the shadow
    }

    @Test func blurredShadowFadesOut() async throws {
        let shadow = MarketingLayout.ImageSlot.Shadow(opacity: 0.8, blur: 60, offsetY: 40)
        let (_, image) = try await render(layout(shadow: shadow), MarketingContent(images: [ScreenshotImage(path: redSquare)]))
        let near = image.pixel(x: 645, y: 915).g, mid = image.pixel(x: 645, y: 960).g, far = image.pixel(x: 645, y: 1100).g
        #expect(near < mid && mid < far)
        #expect(far > 245)
        #expect(near < 200)
    }

    @Test func fadedDeviceFadesItsShadow() async throws {
        let shadow = MarketingLayout.ImageSlot.Shadow(opacity: 1, offsetX: 50)
        let (_, full) = try await render(layout(shadow: shadow), MarketingContent(images: [ScreenshotImage(path: redSquare)]))
        let (_, half) = try await render(layout(shadow: shadow), MarketingContent(images: [ScreenshotImage(path: redSquare, opacity: 0.5)]))
        #expect(full.pixel(x: 870, y: 700).g < 30)
        #expect(abs(half.pixel(x: 870, y: 700).g - 128) < 15)
    }

    @Test func invalidShadowIsALayoutError() {
        var invalid = layout(shadow: .init(opacity: 2))
        #expect(throws: MarketingRenderError.invalidLayout("images[0].shadow.opacity must be between 0 and 1")) { try invalid.validate() }
        invalid = layout(shadow: .init(color: "blue", opacity: 1))
        #expect(throws: MarketingRenderError.self) { try invalid.validate() }
    }

    @Test func boxSizesMatchTheGaussianVariance() {
        for sigma in [5.0, 24.5, 100] {
            let sizes = ShadowBlur.boxSizes(sigma: sigma)
            let variance = sizes.reduce(0.0) { $0 + (Double($1 * $1) - 1) / 12 }
            #expect(abs(variance.squareRoot() - sigma) / sigma < 0.1)
        }
    }
}
