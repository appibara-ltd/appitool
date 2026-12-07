import Foundation
import Testing
@testable import MarketingRenderer

// bg_gradient: decoding, linear / radial geometry, stops, layers and validation.

/// A layout whose slots stay empty (no texts or images in the contents below).
private let emptyLayout = MarketingLayout(
    canvas: .init(width: 400, height: 800),
    header: .init(frame: .init(x: 10, y: 10, width: 380, height: 100), font: .init(maxSize: 60, minSize: 30, weight: .regular), lineHeight: 1.1, maxLines: 1),
    tags: .init(frame: .init(x: 10, y: 600, width: 380, height: 60), font: .init(size: 30, weight: .regular), minGap: 10, distribution: .leading),
    images: [],
    footer: .init(frame: .init(x: 10, y: 700, width: 380, height: 80), font: .init(maxSize: 40, minSize: 20, weight: .regular), lineHeight: 1.1, maxLines: 1)
)

private func render(_ gradient: BackgroundGradient, bgColor: String = "#FFFFFF", bgImage: BackgroundImage = .init()) async throws -> DecodedImage {
    let content = MarketingContent(width: 400, height: 800, bgColor: bgColor, bgGradient: gradient, bgImage: bgImage)
    let result = try await renderMarketingImage(layout: emptyLayout, content: content, options: RenderOptions(font: TestFont.roboto.path))
    return try DecodedImage(result.imageData)
}

private func stops(_ colors: String..., opacity: Double = 1) -> [BackgroundGradient.Stop] {
    colors.enumerated().map { BackgroundGradient.Stop(color: $1, position: Double($0) / Double(colors.count - 1), opacity: opacity) }
}

/// Whether `pixel` is within `tolerance` of the hex color in every channel (JPEG noise, dither).
private func near(_ pixel: (r: Int, g: Int, b: Int), _ hex: String, tolerance: Int = 10) -> Bool {
    let color = try! RGBColor(hex: hex)
    return abs(pixel.r - Int(color.red * 255)) <= tolerance && abs(pixel.g - Int(color.green * 255)) <= tolerance
        && abs(pixel.b - Int(color.blue * 255)) <= tolerance
}

@Suite struct GradientTests {
    // MARK: - Decoding

    @Test func everyKeyIsOptional() throws {
        let content = try MarketingContent.decode(from: Data(##"{"width":400,"height":800,"bg_gradient":{"stops":[{"color":"#000","position":0},{"color":"#FFF","position":1}]}}"##.utf8))
        let gradient = content.bgGradient
        #expect(gradient.type == .linear && gradient.angle == 180 && gradient.layer == .belowImage)
        #expect(gradient.centerX == 0.5 && gradient.centerY == 0.5 && gradient.radius == 0.5 && gradient.opacity == 1)
        #expect(gradient.stops == [.init(color: "#000", position: 0), .init(color: "#FFF", position: 1)])
        #expect(try MarketingContent.decode(from: Data(#"{"width":400,"height":800}"#.utf8)).bgGradient == BackgroundGradient())
    }

    @Test func unknownTypeOrLayerAndStopsWithoutPositionAreRejected() {
        for json in [
            #"{"width":400,"height":800,"bg_gradient":{"type":"conic"}}"#,
            #"{"width":400,"height":800,"bg_gradient":{"layer":"top"}}"#,
            ##"{"width":400,"height":800,"bg_gradient":{"stops":[{"color":"#000"}]}}"##,
        ] {
            #expect(throws: MarketingRenderError.self) { try MarketingContent.decode(from: Data(json.utf8)) }
        }
    }

    // MARK: - Geometry

    @Test func linearDefaultRunsTopToBottom() async throws {
        let image = try await render(BackgroundGradient(stops: stops("#000000", "#FFFFFF")))
        #expect(near(image.pixel(x: 200, y: 1), "#000000"))
        #expect(near(image.pixel(x: 200, y: 798), "#FFFFFF"))
        #expect(near(image.pixel(x: 200, y: 400), "#808080"))
        // Same value across a row.
        #expect(near(image.pixel(x: 5, y: 400), "#808080") && near(image.pixel(x: 395, y: 400), "#808080"))
    }

    @Test func angleNinetyRunsLeftToRight() async throws {
        let image = try await render(BackgroundGradient(angle: 90, stops: stops("#FF0000", "#0000FF")))
        #expect(near(image.pixel(x: 1, y: 400), "#FF0000"))
        #expect(near(image.pixel(x: 398, y: 400), "#0000FF"))
        #expect(near(image.pixel(x: 1, y: 5), "#FF0000") && near(image.pixel(x: 398, y: 795), "#0000FF"))
    }

    @Test func diagonalAngleReachesTheCorners() async throws {
        // As in CSS, the gradient line is long enough that opposite corners get the end colors.
        let image = try await render(BackgroundGradient(angle: 135, stops: stops("#000000", "#FFFFFF")))
        #expect(near(image.pixel(x: 0, y: 0), "#000000", tolerance: 14))
        #expect(near(image.pixel(x: 399, y: 799), "#FFFFFF", tolerance: 14))
    }

    @Test func radialGrowsFromItsCenter() async throws {
        let gradient = BackgroundGradient(type: .radial, centerX: 0.25, centerY: 0.25, radius: 0.2, stops: stops("#FFFFFF", "#000000"))
        let image = try await render(gradient)
        #expect(near(image.pixel(x: 100, y: 200), "#FFFFFF"))
        // Beyond the radius (0.2 × diagonal ≈ 179 px) the last color continues.
        #expect(near(image.pixel(x: 350, y: 700), "#000000"))
        #expect(near(image.pixel(x: 100, y: 390), "#000000"))
    }

    @Test func equalPositionsMakeAHardEdge() async throws {
        let gradient = BackgroundGradient(stops: [
            .init(color: "#FF0000", position: 0), .init(color: "#FF0000", position: 0.5),
            .init(color: "#0000FF", position: 0.5), .init(color: "#0000FF", position: 1),
        ])
        let image = try await render(gradient)
        #expect(near(image.pixel(x: 200, y: 390), "#FF0000", tolerance: 16))
        #expect(near(image.pixel(x: 200, y: 410), "#0000FF", tolerance: 16))
    }

    // MARK: - Opacity and layers

    @Test func transparentStopsShowTheBackgroundColor() async throws {
        let gradient = BackgroundGradient(stops: [.init(color: "#000000", position: 0, opacity: 0), .init(color: "#000000", position: 1)])
        let image = try await render(gradient, bgColor: "#FF0000")
        #expect(near(image.pixel(x: 200, y: 1), "#FF0000"))
        #expect(near(image.pixel(x: 200, y: 798), "#000000"))
        let faded = try await render(BackgroundGradient(stops: stops("#000000", "#000000"), opacity: 0.5), bgColor: "#FFFFFF")
        #expect(near(faded.pixel(x: 200, y: 400), "#808080"))
    }

    @Test func layerPutsTheGradientBelowOrAboveTheBackgroundImage() async throws {
        let red = BackgroundImage(path: solidPNG(width: 100, height: 100, red: 1, green: 0, blue: 0).base64EncodedString())
        let black = stops("#000000", "#000000")
        let below = try await render(BackgroundGradient(stops: black, layer: .belowImage), bgImage: red)
        #expect(near(below.pixel(x: 200, y: 400), "#FF0000"))
        let above = try await render(BackgroundGradient(stops: black, layer: .aboveImage), bgImage: red)
        #expect(near(above.pixel(x: 200, y: 400), "#000000"))
    }

    @Test func noStopsDrawsNothing() async throws {
        let image = try await render(BackgroundGradient(type: .radial, angle: 45), bgColor: "#336699")
        #expect(near(image.pixel(x: 200, y: 400), "#336699"))
    }

    // MARK: - Dithering

    @Test func slowGradientsAreDithered() throws {
        // 12 levels over 800 rows: without dithering every pixel of a row would be equal.
        let canvas = Canvas(width: 8, height: 800)
        canvas.fill(.white)
        let fill = try #require(try GradientFill(BackgroundGradient(stops: stops("#202020", "#2C2C2C"))))
        fill.draw(on: canvas)
        // Row 433 sits halfway between two levels (32 + 12 × 433.5 / 800 ≈ 38.5).
        let row = (0..<8).map { canvas.pixels[(433 * 8 + $0) * 4] }
        #expect(Set(row) == [38, 39])
        // On average the row keeps the exact value.
        #expect(abs(Double(row.map(Int.init).reduce(0, +)) / 8 - 38.5) < 0.3)
    }

    // MARK: - Validation

    @Test(arguments: [
        (BackgroundGradient(stops: [.init(color: "#000", position: 0)]), "bg_gradient.stops needs at least 2 stops, got 1"),
        (BackgroundGradient(stops: [.init(color: "#000", position: 0.6), .init(color: "#FFF", position: 0.4)]),
         "bg_gradient.stops[1].position must not be smaller than the previous stop's (0.6)"),
        (BackgroundGradient(stops: [.init(color: "black", position: 0), .init(color: "#FFF", position: 1)]),
         "bg_gradient.stops[0].color must be #RRGGBB or #RGB, got \"black\""),
        (BackgroundGradient(stops: [.init(color: "#000", position: 0), .init(color: "#FFF", position: 1.5)]),
         "bg_gradient.stops[1].position must be between 0 and 1, got 1.5"),
        (BackgroundGradient(stops: [.init(color: "#000", position: 0, opacity: 2), .init(color: "#FFF", position: 1)]),
         "bg_gradient.stops[0].opacity must be between 0 and 1, got 2.0"),
        (BackgroundGradient(stops: stops("#000", "#FFF"), opacity: -1), "bg_gradient.opacity must be between 0 and 1, got -1.0"),
        (BackgroundGradient(type: .radial, radius: 0, stops: stops("#000", "#FFF")), "bg_gradient.radius must be greater than 0 and at most 10, got 0.0"),
        (BackgroundGradient(angle: 720, stops: stops("#000", "#FFF")), "bg_gradient.angle must be between -360 and 360, got 720.0"),
        (BackgroundGradient(stops: Array(repeating: .init(color: "#000", position: 0), count: 65)), "bg_gradient.stops has 65 stops, at most 64 are allowed"),
    ])
    func invalidGradientsFailBeforeRendering(gradient: BackgroundGradient, message: String) async {
        await #expect(throws: MarketingRenderError.invalidContent(message)) { _ = try await render(gradient) }
    }
}
