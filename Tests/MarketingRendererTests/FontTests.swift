import Foundation
import Testing
@testable import MarketingRenderer

@Suite struct FontTests {
    @Test func variableFontHasAWeightAxis() {
        #expect(testFonts.faces[0].weightAxis != nil)
        #expect(testFonts.faces[0].weightAxis == 100...900)
    }

    /// Heavier weights on the `wght` axis draw wider glyphs.
    @Test func weightFollowsTheAxis() {
        let widths = [FontWeight.regular, .semibold, .black].map {
            TextShaper.shape("Hello World", font: testFonts.font(size: 100, weight: $0), rightToLeft: false).width
        }
        #expect(widths[0] < widths[1] && widths[1] < widths[2])
    }

    /// One provider can be used from many threads at once (its caches are locked).
    @Test func sharedProviderIsThreadSafe() async {
        let fonts = testFonts
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<32 {
                group.addTask {
                    let weight = FontWeight.allCases[index % FontWeight.allCases.count]
                    let line = TextShaper.shape("Thread \(index) abcdefghijklmnopqrstuvwxyz", font: fonts.font(size: Double(20 + index), weight: weight), rightToLeft: false)
                    var rasterizer = PathRasterizer()
                    GlyphOutlines.add(line, x: 0, baseline: 50, to: &rasterizer)
                    _ = rasterizer.rasterize()
                }
            }
        }
    }

    @Test func missingCharactersAreReported() {
        let line = TextShaper.shape("A★B", font: testFonts.font(size: 40, weight: .regular), rightToLeft: false)
        #expect(line.missingCharacters == ["★"])
        #expect(line.glyphs.count == 3)
    }

    /// Right-to-left runs come out in visual order: the first logical character is drawn last.
    @Test func rightToLeftRunsAreReversed() {
        let font = testFonts.font(size: 40, weight: .regular)
        let mixed = TextShaper.shape("abc אבג", font: font, rightToLeft: false)
        #expect(mixed.glyphs.count == 7)
        #expect(TextShaper.resolveDirections(Array("abc אבג".unicodeScalars), rightToLeft: false) == [false, false, false, false, true, true, true])
    }

    /// Arabic decimal and thousands separators keep a number in one left-to-right run.
    @Test func arabicNumberSeparatorsStayInTheNumber() {
        // "٤٫٨ من ١٬٢٠٠": digits and separators left-to-right, the word and spaces right-to-left.
        let directions = TextShaper.resolveDirections(Array("٤٫٨ من ١٬٢٠٠".unicodeScalars), rightToLeft: true)
        #expect(directions == [false, false, false, true, true, true, true, false, false, false, false, false])
    }

    /// Characters the main font lacks come from the fallback font: no missing-glyph warning.
    @Test func fallbackFontDrawsMissingCharacters() async throws {
        let arabic = TestFont.arabic.path
        let content = MarketingContent(
            width: 1290, height: 2796, header: "مرحبا Hello", images: [], footer: "", tags: [], bgColor: "#FFFFFF",
            bgImage: BackgroundImage(), bezel: PhoneBezel(), laurel: LaurelImages()
        )
        let result = try await MarketingRenderer.renderMarketingImage(
            layout: try .fixture(id: 1), content: content,
            options: RenderOptions(font: testFontPath, fallbackFonts: [arabic], rightToLeft: true)
        )
        #expect(result.warnings.isEmpty)
    }

    @Test func missingGlyphWarningNamesTheField() async throws {
        let content = MarketingContent(
            width: 1290, height: 2796, header: "", images: [], footer: "Hi ★", tags: [], bgColor: "#FFFFFF",
            bgImage: BackgroundImage(), bezel: PhoneBezel(), laurel: LaurelImages()
        )
        let result = try await renderMarketingImage(layout: try .fixture(id: 1), content: content)
        #expect(result.warnings == [.missingGlyphs(field: "footer", characters: "★")])
    }
}

@Suite struct OrderedJSONTests {
    private struct Sample: Encodable {
        var flag = true
        var off = false
        var count = 1
        var ratio = 1.08
    }

    /// Booleans stay booleans and numbers keep their shortest form on every platform.
    @Test func booleansAndNumbersKeepTheirForm() throws {
        let json = String(decoding: try OrderedJSON.encode(Sample(), keyOrder: ["flag", "off", "count", "ratio"]), as: UTF8.self)
        #expect(json == "{\n  \"flag\": true,\n  \"off\": false,\n  \"count\": 1,\n  \"ratio\": 1.08\n}\n")
    }
}
