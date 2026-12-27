import Foundation
import Testing
@testable import MarketingRenderer
#if canImport(CoreGraphics)
import CoreGraphics // CGRect members only (see Sources/MarketingRenderer/Geometry.swift)
#endif

/// Frames seen at an angle: the corners stored in the PNG, the projection, and the drawing.
@Suite struct PerspectiveTests {
    typealias Point = (x: Double, y: Double)

    /// A 200x400 frame with a screen of 100x200 whose corners are these.
    static let corners = [CGPoint(x: 60, y: 40), CGPoint(x: 150, y: 60), CGPoint(x: 140, y: 340), CGPoint(x: 40, y: 300)]
    static let screenSize = CGSize(width: 100, height: 200)
    static let text = #"{"version":1,"size":[100,200],"corners":[[60,40],[150,60],[140,340],[40,300]]}"#

    // MARK: - Helpers

    /// `png` with a `tEXt` chunk after its header, or before its end.
    static func adding(_ text: String, keyword: String = "appitool-screen", to png: Data, atEnd: Bool = false) -> Data {
        func bigEndian(_ value: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - 8 * $0)) } }
        let body = Array(keyword.utf8) + [0] + Array(text.utf8)
        // The CRC isn't checked by the reader: zeros do.
        let chunk = Data(bigEndian(body.count) + Array("tEXt".utf8) + body + [0, 0, 0, 0])
        let position = atEnd ? png.count - 12 : 33
        return png.prefix(position) + chunk + png.suffix(from: png.startIndex + position)
    }

    /// Dark gray with a transparent screen of the given corners and a 5 px transparent margin.
    static func frame(corners: [CGPoint] = corners, width: Int = 200, height: Int = 400) throws -> Data {
        var image = RasterImage(width: width, height: height)
        for y in 5..<(height - 5) {
            for x in 5..<(width - 5) {
                let px = Double(x) + 0.5, py = Double(y) + 0.5
                let isScreen = corners.indices.allSatisfy { index in
                    let a = corners[index], b = corners[(index + 1) % 4]
                    return (b.x - a.x) * (py - a.y) - (b.y - a.y) * (px - a.x) > 0
                }
                if isScreen { continue }
                for (channel, value) in [40, 40, 40, 255].enumerated() { image.pixels[(y * width + x) * 4 + channel] = UInt8(value) }
            }
        }
        return try ImageCodec.encodePNG(image)
    }

    /// Red, green / blue, yellow quarters.
    static func quarters(width: Int = 300, height: Int = 600) -> Data {
        let w = Double(width) / 2, h = Double(height) / 2
        return png(width: width, height: height) { context in // bottom-left origin
            fill(context, CGRect(x: 0, y: h, width: w, height: h), 1, 0, 0)
            fill(context, CGRect(x: w, y: h, width: w, height: h), 0, 1, 0)
            fill(context, CGRect(x: 0, y: 0, width: w, height: h), 0, 0, 1)
            fill(context, CGRect(x: w, y: 0, width: w, height: h), 1, 1, 0)
        }
    }

    /// The frame's screen area (110 px wide, from x 40, y 40) is drawn 440 px wide at (300, 600).
    static func onCanvas(_ x: Double, _ y: Double) -> Point { (300 + (x - 40) * 4, 600 + (y - 40) * 4) }

    static func layout(rotation: Int = 0, shadow: Double = 0) -> MarketingLayout {
        var layout = try! MarketingLayout.fixture(id: 1)
        var slot = MarketingLayout.ImageSlot(width: 440, anchor: .topLeft, x: 300, y: 600)
        slot.rotation = .init(anchor: .center, degree: rotation)
        slot.shadow = .init(color: "#000000", opacity: shadow, blur: 40, offsetX: 0, offsetY: 20)
        layout.images = [slot]
        return layout
    }

    static func render(
        _ screenshot: Data, frame: Data, layout: MarketingLayout = layout(), opacity: Double = 1, offsetX: Double = 0,
        anchor: BackgroundPosition? = nil, cache: RenderCache? = nil
    ) async throws -> Data {
        var image = ScreenshotImage(path: "shot", offsetX: offsetX, opacity: opacity)
        if let anchor { image.screenAnchor = anchor }
        let content = MarketingContent(width: 1290, height: 2796, images: [image], bgColor: "#FFFFFF", bezel: PhoneBezel(path: "frame"))
        let options = RenderOptions(font: testFontPath, jpegQuality: 1, files: ["shot": screenshot, "frame": frame], cache: cache)
        return try await renderMarketingImage(layout: layout, content: content, options: options).imageData
    }

    static func color(_ image: DecodedImage, _ point: Point) -> String {
        let pixel = image.pixel(x: Int(point.x), y: Int(point.y))
        return [pixel.r, pixel.g, pixel.b].map { $0 > 200 ? "1" : $0 < 60 ? "0" : "?" }.joined()
    }

    static func close(_ point: Point?, _ x: Double, _ y: Double, tolerance: Double = 0.02) -> Bool {
        guard let point else { return false }
        return abs(point.x - x) <= tolerance && abs(point.y - y) <= tolerance
    }

    // MARK: - Projection

    /// Expected points come from a linear solver, not from this code.
    @Test func projectsKnownPoints() throws {
        let small = try #require(Projection(from: Self.screenSize, to: Self.corners))
        #expect(Self.close(small.apply(50, 100), 96.48, 176.78))
        #expect(Self.close(small.apply(25, 50), 77.47, 105.50))
        #expect(Self.close(small.apply(50, 0), 103.70, 49.71))

        let phone = CGSize(width: 1206, height: 2622)
        let right = try #require(Projection(from: phone, to: [
            CGPoint(x: 594.74, y: 54.11), CGPoint(x: 1630.82, y: 36.33), CGPoint(x: 1126.71, y: 2504.27), CGPoint(x: 0.44, y: 2352.64),
        ]))
        #expect(Self.close(right.apply(603, 1311), 836.04, 1165.49))
        #expect(Self.close(right.apply(301.5, 655.5), 710.04, 585.16))
        let flat = try #require(Projection(from: phone, to: [
            CGPoint(x: 849.22, y: 2.93), CGPoint(x: 1876.23, y: 202.25), CGPoint(x: 1286.5, y: 1887.78), CGPoint(x: -11.39, y: 1575.53),
        ]))
        #expect(Self.close(flat.apply(603, 1311), 1037.09, 812.74))
    }

    @Test func projectsCornersAndBack() throws {
        let projection = try #require(Projection(from: Self.screenSize, to: Self.corners))
        let inverse = try #require(projection.inverted)
        for (index, point) in [(0.0, 0.0), (100, 0), (100, 200), (0, 200)].enumerated() {
            let corner = Self.corners[index]
            #expect(Self.close(projection.apply(point.0, point.1), corner.x, corner.y, tolerance: 1e-9))
            #expect(Self.close(inverse.apply(corner.x, corner.y), point.0, point.1, tolerance: 1e-9))
        }
    }

    @Test func combinesWithAffineTransforms() throws {
        let projection = try #require(Projection(from: Self.screenSize, to: Self.corners))
        let first = Transform2D.scale(0.5, 0.25).then(.translation(3, 7)), next = Transform2D.rotation(degrees: 30).then(.translation(-5, 11))
        let start = first.apply(40, 90)
        let middle = try #require(projection.apply(start.x, start.y))
        let end = next.apply(middle.x, middle.y)
        #expect(Self.close(projection.after(first).then(next).apply(40, 90), end.x, end.y, tolerance: 1e-9))
    }

    // MARK: - Reading the corners

    @Test(arguments: [false, true])
    func readsTheScreenFromThePNG(atEnd: Bool) throws {
        let frame = Self.adding(Self.text, to: try Self.frame(), atEnd: atEnd)
        let geometry = try BezelGeometry.analyze(ImageLoader.decode(frame, from: "test"), data: frame, source: "test")
        #expect(geometry.perspective?.size == Self.screenSize)
        #expect(geometry.perspective?.corners == Self.corners)
    }

    @Test func otherFilesHaveNoScreen() throws {
        let frame = try Self.frame()
        #expect(try BezelScreen.embedded(in: frame, source: "test") == nil)
        #expect(try BezelScreen.embedded(in: Self.adding("x", keyword: "Comment", to: frame), source: "test") == nil)
        #expect(try BezelScreen.embedded(in: Self.adding("x", keyword: "appitool-screens", to: frame), source: "test") == nil)
        #expect(try BezelScreen.embedded(in: Data(), source: "test") == nil)
        #expect(try BezelScreen.embedded(in: Data([0xFF, 0xD8, 0xFF, 0xE0]), source: "test") == nil)
        // A chunk that claims to be longer than the file, and one cut off by the end of the file.
        #expect(try BezelScreen.embedded(in: frame.prefix(33) + Data([0xFF, 0xFF, 0xFF, 0xFF]) + frame.suffix(40), source: "test") == nil)
        #expect(try BezelScreen.embedded(in: Self.adding(Self.text, to: frame).prefix(80), source: "test") == nil)
    }

    @Test(arguments: [
        ("not JSON", "hello"),
        ("no corners", #"{"version":1,"size":[100,200]}"#),
        ("newer version", #"{"version":2,"size":[100,200],"corners":[[60,40],[150,60],[140,340],[40,300]]}"#),
        ("one size", #"{"version":1,"size":[100],"corners":[[60,40],[150,60],[140,340],[40,300]]}"#),
        ("no height", #"{"version":1,"size":[100,0],"corners":[[60,40],[150,60],[140,340],[40,300]]}"#),
        ("three corners", #"{"version":1,"size":[100,200],"corners":[[60,40],[150,60],[140,340]]}"#),
        ("half a point", #"{"version":1,"size":[100,200],"corners":[[60,40],[150,60],[140,340],[40]]}"#),
        ("counterclockwise", #"{"version":1,"size":[100,200],"corners":[[60,40],[40,300],[140,340],[150,60]]}"#),
        ("crossed", #"{"version":1,"size":[100,200],"corners":[[60,40],[140,340],[150,60],[40,300]]}"#),
        ("not convex", #"{"version":1,"size":[100,200],"corners":[[60,40],[150,60],[70,80],[40,300]]}"#),
        ("a line", #"{"version":1,"size":[100,200],"corners":[[0,0],[1,1],[2,2],[3,3]]}"#),
    ])
    func invalidScreenDataThrows(_ input: (name: String, text: String)) async throws {
        let frame = Self.adding(input.text, to: try Self.frame())
        do {
            _ = try await Self.render(Self.quarters(), frame: frame)
            Issue.record("\(input.name) was accepted")
        } catch let MarketingRenderError.bezelScreenInvalid(source, _) {
            #expect(source == "frame")
        }
    }

    // MARK: - Drawing

    /// Each quarter of the screenshot is where the projection puts it.
    @Test func drawsTheScreenshotInPerspective() async throws {
        let image = try DecodedImage(await Self.render(Self.quarters(), frame: Self.adding(Self.text, to: Self.frame())))
        let projection = try #require(Projection(from: Self.screenSize, to: Self.corners))
        // Close to the center lines on both sides, where a flat drawing has other colors.
        for (u, v, expected) in [(46.0, 96.0, "100"), (54, 96, "010"), (46, 104, "001"), (54, 104, "110"),
                                 (8, 8, "100"), (92, 8, "010"), (8, 192, "001"), (92, 192, "110"), (46, 5, "100"), (54, 195, "110")] {
            let point = try #require(projection.apply(u, v))
            #expect(Self.color(image, Self.onCanvas(point.x, point.y)) == expected, "at \(u), \(v)")
        }
        #expect(Self.color(image, Self.onCanvas(20, 200)) == "000") // frame
        #expect(Self.color(image, Self.onCanvas(-10, 200)) == "111") // beside it
    }

    /// Corners of an upright screen draw the same picture as a frame without corners.
    @Test func uprightCornersLookLikeAFlatFrame() async throws {
        let corners = [CGPoint(x: 40, y: 40), CGPoint(x: 160, y: 40), CGPoint(x: 160, y: 280), CGPoint(x: 40, y: 280)]
        let frame = try Self.frame(corners: corners)
        let text = #"{"version":1,"size":[100,200],"corners":[[40,40],[160,40],[160,280],[40,280]]}"#
        let flat = try DecodedImage(await Self.render(Self.quarters(), frame: frame))
        let projected = try DecodedImage(await Self.render(Self.quarters(), frame: Self.adding(text, to: frame)))
        // Scale 440 / 120: the screen is at x 300...740, y 600...1480, and the quarters meet at
        // x 520, y 1040. Only on these lines may the two differ a little: where the color jumps,
        // and at the frame, where the flat screenshot fades at its own edge.
        func isOnLine(_ value: Int, _ lines: [Int]) -> Bool { lines.contains { abs(value - $0) <= 6 } }
        var largest = 0
        for y in stride(from: 560, to: 1520, by: 3) where !isOnLine(y, [600, 1040, 1480]) {
            for x in stride(from: 260, to: 780, by: 3) where !isOnLine(x, [300, 520, 740]) {
                let a = flat.pixel(x: x, y: y), b = projected.pixel(x: x, y: y)
                largest = max(largest, abs(a.r - b.r), abs(a.g - b.g), abs(a.b - b.b))
            }
        }
        #expect(largest <= 2, "\(largest)")
    }

    /// The page is white, the screenshot and the frame are dark: along the edge between them no
    /// more white may show than with the same frame drawn flat, whose edge the mask cuts alike.
    @Test(arguments: [0, 17, 90])
    func leavesNoGapAtTheFrame(rotation: Int) async throws {
        let blue = solidPNG(width: 300, height: 600, red: 0, green: 0, blue: 0.6)
        let layout = Self.layout(rotation: rotation), frame = try Self.frame()
        let center = Self.onCanvas(100, 200) // of the frame image, the pivot
        let turn = Transform2D.rotation(degrees: Double(rotation), around: CGPoint(x: center.x, y: center.y))
        func brightest(_ image: DecodedImage) -> Int {
            var brightest = 0
            for index in 0..<4 {
                let a = Self.corners[index], b = Self.corners[(index + 1) % 4]
                for step in 0...200 {
                    let t = Double(step) / 200
                    let onEdge = Self.onCanvas(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t)
                    let point = turn.apply(onEdge.x, onEdge.y)
                    for dy in -6...6 {
                        for dx in -6...6 { brightest = max(brightest, image.pixel(x: Int(point.x) + dx, y: Int(point.y) + dy).g) }
                    }
                }
            }
            return brightest
        }
        let flat = brightest(try DecodedImage(await Self.render(blue, frame: frame, layout: layout)))
        let angled = brightest(try DecodedImage(await Self.render(blue, frame: Self.adding(Self.text, to: frame), layout: layout)))
        #expect(angled <= flat + 4, "angled \(angled), flat \(flat)")
    }

    /// A screenshot taller than the screen is cut along the phone: `screen_anchor` decides
    /// which end stays.
    @Test func screenAnchorWorksAlongThePhone() async throws {
        let tall = Self.quarters(width: 300, height: 1200) // twice as tall as the screen
        let frame = Self.adding(Self.text, to: try Self.frame())
        let projection = try #require(Projection(from: Self.screenSize, to: Self.corners))
        let left = try #require(projection.apply(20, 100)), right = try #require(projection.apply(80, 100))
        for (anchor, expected) in [(BackgroundPosition.topCenter, ["100", "010"]), (.bottomCenter, ["001", "110"])] {
            let image = try DecodedImage(await Self.render(tall, frame: frame, anchor: anchor))
            #expect([left, right].map { Self.color(image, Self.onCanvas($0.x, $0.y)) } == expected)
        }
    }

    @Test func turnsFadesAndLeavesTheCanvasWithItsFrame() async throws {
        let frame = Self.adding(Self.text, to: try Self.frame())
        let red = solidPNG(width: 300, height: 600, red: 1, green: 0, blue: 0)
        let middle = Self.onCanvas(96, 177)

        let turned = try DecodedImage(await Self.render(Self.quarters(), frame: frame, layout: Self.layout(rotation: 180)))
        let center = Self.onCanvas(100, 200)
        let corner = Self.onCanvas(70, 60) // red, near the top left corner
        #expect(Self.color(turned, (2 * center.x - corner.x, 2 * center.y - corner.y)) == "100")

        let faded = try DecodedImage(await Self.render(red, frame: frame, layout: Self.layout(shadow: 0.5), opacity: 0.5))
        let pixel = faded.pixel(x: Int(middle.x), y: Int(middle.y))
        // Half of the red over white, darkened by the shadow behind it.
        #expect(pixel.r > pixel.g + 80 && pixel.g > 40 && pixel.g < 160, "\(pixel)")

        // The left half of the phone is outside.
        let outside = try DecodedImage(await Self.render(red, frame: frame, offsetX: -500))
        #expect(Self.color(outside, (middle.x - 500, middle.y)) == "100")
        #expect(Self.color(outside, (middle.x + 300, middle.y)) == "111")
    }

    /// Decoded images, frames, shrunk screenshots and shadows from the cache change nothing.
    @Test func cacheGivesTheSameBytes() async throws {
        let frame = Self.adding(Self.text, to: try Self.frame()), layout = Self.layout(rotation: -12, shadow: 0.4)
        let shot = Self.quarters(width: 900, height: 1800)
        let expected = try await Self.render(shot, frame: frame, layout: layout)
        let cache = RenderCache()
        for _ in 0..<2 { #expect(try await Self.render(shot, frame: frame, layout: layout, cache: cache) == expected) }
        #expect(cache.scaledCount > 0 && cache.shadowCount == 1)
        // The same picture without corners is another file, so it isn't mixed up with this one.
        #expect(try await Self.render(shot, frame: Self.frame(), layout: layout, cache: cache) != expected)
    }
}
