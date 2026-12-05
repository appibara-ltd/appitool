import CHarfBuzz
import Foundation
import Testing
@testable import MarketingRenderer

/// Color emoji from a fallback font. Uses Noto Color Emoji in both formats (COLRv1 vectors
/// and CBDT bitmaps), downloaded by `TestFont`, so the tests also run on Linux.
@Suite struct EmojiTests {
    static let emojiFonts: [TestFont] = [.emojiCOLRv1, .emojiCBDT]

    private func provider(_ emojiFont: TestFont) throws -> FontProvider {
        let path = emojiFont.path
        let main = try FontFace(data: Data(contentsOf: URL(fileURLWithPath: testFontPath)), source: testFontPath)
        let emoji = try FontFace(data: Data(contentsOf: URL(fileURLWithPath: path)), source: path)
        return FontProvider(main: main, fallbacks: [emoji])
    }

    @Test(arguments: emojiFonts)
    func fontIsDetectedAsColor(_ emojiFont: TestFont) throws {
        let fonts = try provider(emojiFont)
        #expect(!fonts.faces[0].hasColorGlyphs)
        #expect(fonts.faces[1].hasColorGlyphs)
    }

    /// ZWJ sequences, skin tones, flags and keycaps are shaped into one color glyph each.
    @Test(arguments: emojiFonts)
    func sequencesBecomeOneColorGlyph(_ emojiFont: TestFont) throws {
        let font = try provider(emojiFont).font(size: 120, weight: .regular)
        for emoji in ["🚀", "👨‍👩‍👧", "👋🏽", "🇹🇷", "1️⃣", "#️⃣", "❤️", "✍️"] {
            let line = TextShaper.shape(emoji, font: font, rightToLeft: false)
            #expect(line.glyphs.count == 1, "\(emoji): \(line.glyphs.count) glyphs")
            #expect(line.missingCharacters.isEmpty, "\(emoji) reported missing")
            if let glyph = line.glyphs.first {
                #expect(glyph.face == 1, "\(emoji) not from the emoji font")
                #expect(font.instance(glyph.face).isColorGlyph(glyph.glyph), "\(emoji) is not a color glyph")
            }
        }
    }

    /// Text around emoji stays in the main font, spaces after an emoji included
    /// (an emoji font's space is as wide as an emoji).
    @Test(arguments: emojiFonts)
    func textAndSpacesStayInTheMainFont(_ emojiFont: TestFont) throws {
        let font = try provider(emojiFont).font(size: 60, weight: .regular)
        let line = TextShaper.shape("Go 🚀 now 1 #", font: font, rightToLeft: false)
        #expect(line.missingCharacters.isEmpty)
        #expect(line.glyphs.map(\.face) == [0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0])
    }

    @Test func emojiPresentation() {
        func prefers(_ text: String) -> Bool { TextShaper.prefersEmoji(Array(text.unicodeScalars)) }
        #expect(prefers("🚀"))           // emoji presentation by default
        #expect(prefers("🇹🇷"))          // regional indicators
        #expect(prefers("❤️"))           // U+FE0F
        #expect(prefers("1️⃣"))          // keycap
        #expect(prefers("👋🏽"))          // skin tone
        #expect(prefers("👨‍👩‍👧"))          // ZWJ sequence
        #expect(!prefers("❤"))           // text presentation by default
        #expect(!prefers("1"))
        #expect(!prefers("A"))
        #expect(!prefers("☺︎"))           // U+FE0E asks for text
        #expect(!prefers("🚀\u{FE0E}"))
    }

    /// Emoji are drawn in their own colors, not in the text color.
    @Test(arguments: emojiFonts)
    func emojiAreDrawnInColor(_ emojiFont: TestFont) throws {
        let font = try provider(emojiFont).font(size: 120, weight: .regular)
        let canvas = Canvas(width: 600, height: 200)
        canvas.fill(RGBColor(red: 1, green: 1, blue: 1))
        var drawing = TextDrawing()
        drawing.add(TextShaper.shape("A🚀❤️🇹🇷", font: font, rightToLeft: false), x: 10, baseline: 150)
        drawing.draw(in: canvas, color: RGBColor(red: 0, green: 0, blue: 0))

        var black = 0, red = 0, blue = 0
        for offset in stride(from: 0, to: canvas.pixels.count, by: 4) {
            let r = Int(canvas.pixels[offset]), g = Int(canvas.pixels[offset + 1]), b = Int(canvas.pixels[offset + 2])
            if r < 40 && g < 40 && b < 40 { black += 1 }
            if r > 180 && g < 80 && b < 80 { red += 1 }
            if b > 150 && r < 120 { blue += 1 }
        }
        #expect(black > 500, "the letter A is drawn in the text color")
        #expect(red > 2000, "heart and flag are red (\(red) pixels)")
        #expect(blue > 300, "rocket has blue parts (\(blue) pixels)")
    }

    /// The text color handed to HarfBuzz (for parts that use the foreground color) is BGRA.
    @Test func foregroundColorIsPackedForHarfBuzz() {
        let color = RGBColor(red: 1, green: 0.5, blue: 0).hbColor
        #expect(hb_color_get_red(color) == 255)
        #expect(hb_color_get_green(color) == 128)
        #expect(hb_color_get_blue(color) == 0)
        #expect(hb_color_get_alpha(color) == 255)
    }

    /// With an emoji font as `--fallback-font`, a render has no missing-glyph warning.
    @Test(arguments: emojiFonts)
    func renderWithEmojiFallbackHasNoWarnings(_ emojiFont: TestFont) async throws {
        let path = emojiFont.path
        let content = MarketingContent(
            width: 1290, height: 2796, header: "Launch 🚀 today", images: [], footer: "Made in 🇹🇷 with ❤️", tags: [], bgColor: "#FFFFFF",
            bgImage: BackgroundImage(), bezel: PhoneBezel(), laurel: LaurelImages()
        )
        let result = try await MarketingRenderer.renderMarketingImage(
            layout: try .fixture(id: 1), content: content,
            options: RenderOptions(font: testFontPath, fallbackFonts: [path])
        )
        #expect(result.warnings.isEmpty)
    }

    // MARK: - System emoji font

    /// Without `--fallback-font`, the system's emoji font (Apple Color Emoji on macOS, Noto
    /// Color Emoji from the distribution's package on Linux) is the fallback, if installed.
    @Test func systemEmojiFontIsTheDefaultFallback() async throws {
        let fonts = try await FontProvider.load(testFontPath)
        if let system = FontProvider.systemEmojiFace {
            #expect(fonts.faces.count == 2)
            #expect(fonts.faces[1] === system)
            #expect(system.hasColorGlyphs)
        } else {
            #expect(fonts.faces.count == 1)
        }
    }

    /// Given fallback fonts replace the system emoji font.
    @Test func givenFallbacksReplaceTheSystemEmojiFont() async throws {
        let path = TestFont.emojiCBDT.path
        let fonts = try await FontProvider.load(testFontPath, fallbacks: [path])
        #expect(fonts.faces.map(\.source) == [testFontPath, path])
    }

    /// The first existing color font wins; missing files and fonts without color glyphs are skipped.
    @Test func systemEmojiLookupSkipsMissingAndPlainFonts() throws {
        let colrv1 = TestFont.emojiCOLRv1.path
        #expect(FontProvider.firstFace(in: ["/nonexistent/Emoji.ttf", testFontPath, colrv1], where: \.hasColorGlyphs)?.source == colrv1)
        #expect(FontProvider.firstFace(in: ["/nonexistent/Emoji.ttf", testFontPath], where: \.hasColorGlyphs) == nil)
    }

    /// A memory-mapped face shapes and draws like one read into memory.
    @Test(arguments: emojiFonts)
    func mappedFontMatchesReadFont(_ emojiFont: TestFont) throws {
        let path = emojiFont.path
        let main = try FontFace(data: Data(contentsOf: URL(fileURLWithPath: testFontPath)), source: testFontPath)
        func render(_ emoji: FontFace) -> [UInt8] {
            let font = FontProvider(main: main, fallbacks: [emoji]).font(size: 80, weight: .regular)
            let canvas = Canvas(width: 400, height: 120)
            var drawing = TextDrawing()
            drawing.add(TextShaper.shape("A🚀🇹🇷👋🏽", font: font, rightToLeft: false), x: 0, baseline: 90)
            drawing.draw(in: canvas, color: RGBColor(red: 0, green: 0, blue: 0))
            return canvas.pixels
        }
        let read = try FontFace(data: Data(contentsOf: URL(fileURLWithPath: path)), source: path)
        #expect(render(try FontFace(mappingFile: path)) == render(read))
    }
}
