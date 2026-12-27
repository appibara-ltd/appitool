import Foundation
import Testing
@testable import MarketingRenderer

// Named fonts (`render.fonts`, `--named-font`) and `scale`, for words and for whole texts.

private func face(_ font: TestFont) -> FontFace {
    try! FontFace(data: Data(contentsOf: URL(fileURLWithPath: font.path)), source: font.path)
}

/// Roboto with "accent" (Playfair Display Italic, variable) and "script" (Great Vibes, static).
private let provider = FontProvider(main: face(.roboto), named: ["accent": face(.playfairItalic), "script": face(.greatVibes)])
private let accent = provider.face(named: "accent")
private let script = provider.face(named: "script")

private func styled(_ spans: [TextSpan], weight: FontWeight = .regular, font: String? = nil) -> StyledText {
    StyledText(RichText(spans: spans), weight: weight, font: font)
}

private func shape(_ spans: [TextSpan], size: Double = 100, rightToLeft: Bool = false) -> ShapedLine {
    TextShaper.shape(styled(spans), font: provider.font(size: size, weight: .regular), rightToLeft: rightToLeft)
}

private func fit(_ spans: [TextSpan], height: Double, maxSize: Double = 100, minSize: Double = 100, maxLines: Int = 3) throws -> TextBlock {
    try #require(TextLayout.fit(
        styled(spans), in: CGRect(x: 0, y: 0, width: 1000, height: height), maxSize: maxSize, minSize: minSize,
        lineHeight: 1.2, maxLines: maxLines, weight: .regular, fonts: provider, rightToLeft: false
    ))
}

@Suite struct NamedFontShapingTests {
    @Test func fontChangesInTheMiddleOfAWord() {
        let line = shape([TextSpan(text: "Co"), TextSpan(text: "ol", font: "accent"), TextSpan(text: "er")])
        #expect(line.glyphs.map(\.face) == [0, 0, accent, accent, 0, 0])
        #expect(line.missingCharacters.isEmpty)
    }

    @Test func spacesBelongToTheirOwnSpan() {
        let line = shape([TextSpan(text: "a", font: "script"), TextSpan(text: " b")])
        #expect(line.glyphs.map(\.face) == [script, 0, 0])
    }

    /// A letter the named font lacks comes from the main font, without a warning.
    @Test func missingLettersFallBackToTheMainFont() throws {
        let instance = provider.font(size: 100, weight: .regular).instance(script)
        try #require(!instance.hasGlyph(for: "ψ") && instance.hasGlyph(for: "a"))
        let line = shape([TextSpan(text: "aψa", font: "script")])
        #expect(line.glyphs.map(\.face) == [script, 0, script])
        #expect(line.missingCharacters.isEmpty)
    }

    /// Named fonts are never used for text that doesn't ask for them.
    @Test func namedFontsAreNotFallbacks() {
        let fonts = FontProvider(main: face(.roboto), named: ["arabic": face(.arabic)])
        let font = fonts.font(size: 100, weight: .regular)
        let plain = TextShaper.shape(styled([TextSpan(text: "مرحبا")]), font: font, rightToLeft: true)
        #expect(!plain.missingCharacters.isEmpty)
        let named = TextShaper.shape(styled([TextSpan(text: "مرحبا", font: "arabic"), TextSpan(text: " Hi")]), font: font, rightToLeft: true)
        #expect(named.missingCharacters.isEmpty)
        // Right to left: the Latin word comes first (leftmost), in the main font.
        #expect(named.glyphs.first?.face == 0)
        #expect(named.glyphs.last?.face == fonts.face(named: "arabic"))
    }

    @Test func scaleMultipliesTheSize() {
        let plain = shape([TextSpan(text: "42")]), double = shape([TextSpan(text: "42", scale: 2)])
        #expect(abs(double.width - plain.width * 2) < 0.5)
        #expect(double.font(for: double.glyphs[0]).size == 200)
        let mixed = shape([TextSpan(text: "42"), TextSpan(text: "42", scale: 2)])
        #expect(abs(mixed.width - plain.width * 3) < 0.5)
        #expect(mixed.glyphs.allSatisfy { $0.y == 0 }) // one baseline
    }

    @Test func namedFontsFollowTheWeightWhenVariable() {
        func width(_ font: String, _ weight: FontWeight) -> Double { shape([TextSpan(text: "Weight", weight: weight, font: font)]).width }
        #expect(width("accent", .regular) != width("accent", .black))
        #expect(width("script", .regular) == width("script", .black))
    }
}

@Suite struct NamedFontLayoutTests {
    @Test func linesGrowOnlyWhereTheTextIsTaller() throws {
        let plain = try fit([TextSpan(text: "one\ntwo\nthree")], height: 2000)
        #expect(plain.lines.extraHeight == 0)
        let small = try fit([TextSpan(text: "one\n"), TextSpan(text: "two", scale: 0.5), TextSpan(text: "\nthree")], height: 2000)
        #expect(small.height == plain.height)

        let big = try fit([TextSpan(text: "one\n"), TextSpan(text: "two", scale: 2), TextSpan(text: "\nthree")], height: 2000)
        #expect(abs(big.height - (plain.height + plain.ascent + plain.descent)) < 0.001)
        #expect(big.lines.extraOffset(0) == 0)
        #expect(abs(big.lines.extraOffset(1) - plain.ascent) < 0.001)
        #expect(abs(big.lines.extraOffset(2) - plain.ascent - plain.descent) < 0.001)
        // The covered area includes the taller line.
        #expect(abs(big.bounds(in: CGRect(x: 0, y: 0, width: 1000, height: 2000)).height - big.height) < 0.001)
    }

    /// A tall font counts with its own metrics.
    @Test func namedFontsBringTheirOwnLineHeight() {
        let font = provider.font(size: 100, weight: .regular)
        let line = shape([TextSpan(text: "a"), TextSpan(text: "b", font: "script")])
        let metrics = font.instance(script).verticalMetrics
        #expect(line.extraAscent == max(0, metrics.ascender * font.scale(script) - font.ascent))
        #expect(line.extraDescent == max(0, metrics.descender * font.scale(script) - font.descent))
        #expect(line.extraAscent + line.extraDescent > 0)
    }

    @Test func extraHeightShrinksTheText() throws {
        let height = try fit([TextSpan(text: "one\ntwo")], height: 2000).height
        #expect(try fit([TextSpan(text: "one\ntwo")], height: height, minSize: 20).fontSize == 100)
        let scaled = try fit([TextSpan(text: "one\n"), TextSpan(text: "two", scale: 2)], height: height, minSize: 20)
        #expect(scaled.fontSize < 100)
        #expect(scaled.height <= height && !scaled.truncated)
        let line = scaled.lines[1]
        #expect(line.font(for: line.glyphs[0]).size == scaled.fontSize * 2)
    }

    @Test func truncationLeavesRoomForTallLines() throws {
        let height = try fit([TextSpan(text: "one\ntwo\nthree")], height: 2000).height
        let block = try fit([TextSpan(text: "one\ntwo "), TextSpan(text: "big\nthree\nfour", font: "accent", scale: 2)], height: height)
        #expect(block.truncated)
        #expect(block.lines.count < 3)
        #expect(block.height <= height)
        // The "…" keeps the style of the text before it.
        let last = try #require(block.lines.last), glyph = try #require(last.glyphs.last)
        #expect(last.font(for: glyph).size == (last.styles[glyph.style].scale) * 100)
    }

    @Test func layoutFontIsTheDefaultAndMainGoesBack() {
        let text = styled([TextSpan(text: "a"), TextSpan(text: "b", font: "main"), TextSpan(text: "c", font: "script")], font: "accent")
        #expect(text.styles.map(\.font) == ["accent", nil, "script"])
        let line = TextShaper.shape(text, font: provider.font(size: 50, weight: .regular), rightToLeft: false)
        #expect(line.glyphs.map(\.face) == [accent, 0, script])
    }
}

@Suite struct NamedFontRenderTests {
    private func layout(header: String? = nil, tags: String? = nil, footer: String? = nil) -> MarketingLayout {
        MarketingLayout(
            canvas: .init(width: 600, height: 800),
            header: .init(frame: .init(x: 20, y: 20, width: 560, height: 300), font: .init(maxSize: 80, minSize: 40, weight: .bold, name: header), lineHeight: 1.1, maxLines: 3),
            tags: .init(frame: .init(x: 20, y: 350, width: 560, height: 100), font: .init(size: 40, weight: .bold, name: tags), minGap: 20, distribution: .leading),
            images: [],
            footer: .init(frame: .init(x: 20, y: 500, width: 560, height: 200), font: .init(maxSize: 50, minSize: 30, weight: .bold, name: footer), lineHeight: 1.1, maxLines: 2)
        )
    }

    private func content(_ header: RichText = "Header") -> MarketingContent {
        var content = MarketingContent(width: 600, height: 800)
        content.header = header
        content.footer = "Footer"
        content.tags = [MarketingRenderer.Tag(text: "Tag")]
        content.bgColor = "#FFFFFF"
        return content
    }

    private func render(
        _ layout: MarketingLayout, _ content: MarketingContent,
        fonts: [String: String] = ["accent": TestFont.playfairItalic.path, "script": TestFont.greatVibes.path], cache: RenderCache? = nil
    ) async throws -> RenderResult {
        try await renderMarketingImage(layout: layout, content: content, options: RenderOptions(font: TestFont.roboto.path, fonts: fonts, cache: cache))
    }

    @Test func unusedFontsChangeNothing() async throws {
        let plain = try await render(layout(), content(), fonts: [:])
        let named = try await render(layout(), content())
        #expect(plain.imageData == named.imageData)
        #expect(plain.warnings == named.warnings)
        // Neutral values written out are the same image too.
        let neutral = try await render(layout(header: "main"), content([TextSpan(text: "Header", font: "main", scale: 1)].rich))
        #expect(neutral.imageData == plain.imageData)
    }

    @Test func eachSlotCanHaveItsOwnFont() async throws {
        let plain = try await render(layout(), content()).imageData
        let variants = [layout(header: "accent"), layout(tags: "accent"), layout(footer: "accent")]
        var images = Set([plain])
        for variant in variants { images.insert(try await render(variant, content()).imageData) }
        #expect(images.count == 4)
        // A span in the layout's font is the same as the layout naming it.
        let span = try await render(layout(), content([TextSpan(text: "Header", font: "accent")].rich)).imageData
        #expect(try await render(layout(header: "accent"), content()).imageData == span)
    }

    /// The same names with other files must not reuse the cached fonts.
    @Test func cacheTellsNamedFontsApart() async throws {
        let cache = RenderCache()
        let header = [TextSpan(text: "Header", font: "accent")].rich
        let first = try await render(layout(), content(header), fonts: ["accent": TestFont.playfairItalic.path], cache: cache).imageData
        let second = try await render(layout(), content(header), fonts: ["accent": TestFont.greatVibes.path], cache: cache).imageData
        #expect(first != second)
        #expect(try await render(layout(), content(header), fonts: ["accent": TestFont.playfairItalic.path], cache: cache).imageData == first)
    }

    @Test func staticNamedFontsWarnAboutWeights() async throws {
        func warnings(_ layout: MarketingLayout, _ spans: [TextSpan]) async throws -> [RenderWarning] {
            try await render(layout, content(spans.rich)).warnings
        }
        // The slot's weight alone is not worth a warning; one asked for by a span is.
        #expect(try await warnings(layout(), [TextSpan(text: "Header", font: "script")]) == [])
        #expect(try await warnings(layout(), [TextSpan(text: "Header", weight: .black, font: "script")])
            == [.namedFontWeightUnsupported(font: "script", weights: ["black"])])
        #expect(try await warnings(layout(), [TextSpan(text: "Header", weight: .black, font: "accent")]) == [])
        #expect(RenderWarning.namedFontWeightUnsupported(font: "script", weights: ["black"]).description.contains("\"script\""))
    }

    @Test func badNamesScalesAndFilesAreErrors() async throws {
        func message(_ layout: MarketingLayout, _ header: RichText, fonts: [String: String] = ["accent": TestFont.playfairItalic.path]) async -> String {
            do {
                _ = try await render(layout, content(header), fonts: fonts)
                return "no error"
            } catch { return String(describing: error) }
        }
        let unknown = await message(layout(), [TextSpan(text: "a"), TextSpan(text: "b", font: "acent")].rich)
        #expect(unknown.contains(#"header[1].font "acent" is not a named font (known: "main", "accent")"#), "\(unknown)")
        #expect(await message(layout(tags: "x"), "a").contains(#"tags.font.name "x" is not a named font"#))
        #expect(await message(layout(), [TextSpan(text: "a", scale: 0.4)].rich).contains("header[0].scale must be between 0.5 and 3, got 0.4"))
        #expect(await message(layout(), [TextSpan(text: "a", scale: 3.1)].rich).contains("scale must be between"))
        #expect(await message(layout(), "a", fonts: ["main": TestFont.roboto.path]).contains("reserved"))
        #expect(await message(layout(), "a", fonts: ["accent": " "]).contains("has no font file"))
        #expect(await message(layout(), "a", fonts: ["accent": "/nowhere/x.ttf"]).contains("/nowhere/x.ttf"))
    }

    @Test func spansKeepFontAndScaleInJSON() throws {
        let json = #"{"width":600,"height":800,"header":[{"text":"a","font":" accent ","scale":1.5},{"text":"b","font":""}]}"#
        let content = try MarketingContent.decode(from: Data(json.utf8))
        #expect(content.header.spans == [TextSpan(text: "a", font: "accent", scale: 1.5), TextSpan(text: "b")])
        #expect(try MarketingContent.decode(from: content.encodedJSON()).header == content.header)
        let layout = layout(header: "accent")
        #expect(try MarketingLayout.decode(from: layout.encodedJSON()) == layout)
    }
}

@Suite struct NamedFontBatchTests {
    private func manifest(_ change: (String, String) = ("", "")) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("NamedFontBatchTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(contentsOf: marketingExamplesRoot.appendingPathComponent("layouts/large-header.json")).write(to: root.appendingPathComponent("layout.json"))
        var json = """
        {
          "version": 1, "output": "out",
          "render": { "font": "\(TestFont.roboto.path)", "fonts": { "accent": "\(TestFont.playfairItalic.path)", "script": "\(TestFont.greatVibes.path)" } },
          "content": { "bg_color": "#FFFFFF" },
          "locales": { "ar": { "render": { "rtl": true, "fonts": { "accent": "\(TestFont.arabic.path)" } } }, "en": {} },
          "targets": [{ "path": "{locale}", "width": 1290, "height": 2796 }],
          "slides": [{ "name": "hero", "layout": "layout.json", "locales": {
            "ar": { "content": { "header": [{ "text": "مرحبا", "font": "accent" }] } },
            "en": { "content": { "header": [{ "text": "Hello", "font": "accent" }] } } } }]
        }
        """
        if !change.0.isEmpty {
            #expect(json.contains(change.0))
            json = json.replacingOccurrences(of: change.0, with: change.1)
        }
        let url = root.appendingPathComponent("marketing.json")
        try Data(json.utf8).write(to: url)
        return url
    }

    /// A locale points a name at another font and keeps the other names.
    @Test func localesOverrideSingleFonts() async throws {
        let jobs = try await MarketingBatch.plan(manifest: manifest().path)
        let ar = try #require(jobs.first { $0.locale == "ar" }), en = try #require(jobs.first { $0.locale == "en" })
        #expect(en.options.fonts == ["accent": TestFont.playfairItalic.path, "script": TestFont.greatVibes.path])
        #expect(ar.options.fonts == ["accent": TestFont.arabic.path, "script": TestFont.greatVibes.path])
        var warnings: [String] = []
        try await MarketingBatch.render(jobs) { job, found in warnings += found.map { "\(job.locale): \($0)" } }
        #expect(warnings.isEmpty, "\(warnings)") // the Arabic word is drawn with the ar font
        for job in jobs { #expect(FileManager.default.fileExists(atPath: job.outputURL.path)) }
    }

    @Test func mistakesFailBeforeRendering() async throws {
        for (change, message) in [
            ((#""text": "Hello", "font": "accent""#, #""text": "Hello", "font": "nope""#), #"header[0].font "nope" is not a named font"#),
            ((#""script":"#, #""main":"#), "reserved"),
            ((#""text": "Hello", "font": "accent""#, #""text": "Hello", "scale": 9"#), "scale must be between"),
        ] {
            await #expect(performing: { _ = try await MarketingBatch.plan(manifest: manifest(change).path) }, throws: {
                String(describing: $0).contains(message)
            })
        }
    }
}

private extension [TextSpan] {
    var rich: RichText { RichText(spans: self) }
}
