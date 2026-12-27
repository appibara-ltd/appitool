import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import MarketingRenderer
#if canImport(CoreGraphics)
import CoreGraphics // CGRect members only (see Sources/MarketingRenderer/Geometry.swift)
#endif

// Platform-independent test helpers (no CoreGraphics), so the tests also run on Linux.

/// Repository root (this file is Tests/MarketingRendererTests/TestSupport.swift).
let repoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// Example layouts and content served by the docs site.
let marketingExamplesRoot = repoRoot.appendingPathComponent("docs/public/marketing")

// MARK: - Test fonts

/// Fonts the tests render with. They are not in the repository: each is downloaded once
/// per test run from a pinned upstream commit, so the bytes never change.
enum TestFont: CaseIterable {
    /// Roboto, variable (`wdth`, `wght`), OFL.
    case roboto
    /// Noto Naskh Arabic UI, variable (`wght`), OFL.
    case arabic
    /// Playfair Display Italic, variable (`wght`), OFL.
    case playfairItalic
    /// Great Vibes, a static script font, OFL.
    case greatVibes
    /// Noto Color Emoji as COLRv1 vectors, OFL.
    case emojiCOLRv1
    /// Noto Color Emoji as CBDT bitmaps, OFL.
    case emojiCBDT

    var url: URL {
        switch self {
        case .roboto:
            return URL(string: "https://raw.githubusercontent.com/google/fonts/6183fc0d26361f6ddfd6f6b7a736e1467c6d8a43/ofl/roboto/Roboto%5Bwdth,wght%5D.ttf")!
        case .arabic:
            return URL(string: "https://raw.githubusercontent.com/google/fonts/066680e8c55ada1a8f9e8ec43970907db2595b7c/ofl/notonaskharabicui/NotoNaskhArabicUI%5Bwght%5D.ttf")!
        case .playfairItalic:
            return URL(string: "https://raw.githubusercontent.com/google/fonts/6183fc0d26361f6ddfd6f6b7a736e1467c6d8a43/ofl/playfairdisplay/PlayfairDisplay-Italic%5Bwght%5D.ttf")!
        case .greatVibes:
            return URL(string: "https://raw.githubusercontent.com/google/fonts/6183fc0d26361f6ddfd6f6b7a736e1467c6d8a43/ofl/greatvibes/GreatVibes-Regular.ttf")!
        case .emojiCOLRv1:
            return URL(string: "https://raw.githubusercontent.com/googlefonts/noto-emoji/1ffdd21391dd1f25c081fa93a9dea0c7c029442b/2D/fonts/Noto-COLRv1.ttf")!
        case .emojiCBDT:
            return URL(string: "https://raw.githubusercontent.com/googlefonts/noto-emoji/1ffdd21391dd1f25c081fa93a9dea0c7c029442b/2D/fonts/NotoColorEmoji.ttf")!
        }
    }

    /// Local file of the font, downloaded on first use.
    var path: String {
        switch self {
        case .roboto: return robotoFontPath
        case .arabic: return arabicFontPath
        case .playfairItalic: return playfairItalicFontPath
        case .greatVibes: return greatVibesFontPath
        case .emojiCOLRv1: return emojiCOLRv1FontPath
        case .emojiCBDT: return emojiCBDTFontPath
        }
    }
}

// Globals are initialized once, thread-safely, on first access: each font is downloaded
// at most once per test run, even with tests running in parallel.
private let robotoFontPath = download(.roboto)
private let arabicFontPath = download(.arabic)
private let playfairItalicFontPath = download(.playfairItalic)
private let greatVibesFontPath = download(.greatVibes)
private let emojiCOLRv1FontPath = download(.emojiCOLRv1)
private let emojiCBDTFontPath = download(.emojiCBDT)

/// Folder of this test run's downloaded fonts.
private let testFontFolder: URL = {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("MarketingRendererTestFonts-\(ProcessInfo.processInfo.processIdentifier)")
    try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}()

/// Downloads `font` into this run's font folder and returns its path. Stops the test run
/// with a clear message when the download fails, since no font test can pass without it.
private func download(_ font: TestFont) -> String {
    final class Outcome: @unchecked Sendable {
        var data: Data?
        var failure: String?
    }
    let outcome = Outcome()
    let finished = DispatchSemaphore(value: 0)
    var request = URLRequest(url: font.url)
    request.timeoutInterval = 120
    URLSession.shared.dataTask(with: request) { data, response, error in
        if let error {
            outcome.failure = error.localizedDescription
        } else if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            outcome.failure = "HTTP \(http.statusCode)"
        } else {
            outcome.data = data
        }
        finished.signal()
    }.resume()
    finished.wait()
    guard let data = outcome.data, !data.isEmpty else {
        fatalError("Could not download the test font \(font.url.absoluteString): \(outcome.failure ?? "empty response")")
    }
    let file = testFontFolder.appendingPathComponent(font.url.lastPathComponent)
    try! data.write(to: file, options: .atomic)
    return file.path
}

/// The variable test font (Roboto).
var testFontPath: String { TestFont.roboto.path }

/// The test font file, read once.
private let testFontData = try! Data(contentsOf: URL(fileURLWithPath: testFontPath))

/// A fresh provider with the test font (like a render, which creates its own).
var testFonts: FontProvider {
    FontProvider(main: try! FontFace(data: testFontData, source: testFontPath))
}

extension RenderOptions {
    /// Options with the test font.
    init(textColor: String? = nil, jpegQuality: Double = 0.9, baseDirectory: URL? = nil, rightToLeft: Bool = false) {
        self.init(
            font: testFontPath, textColor: textColor, jpegQuality: jpegQuality,
            baseDirectory: baseDirectory, rightToLeft: rightToLeft
        )
    }
}

/// Renders with the test font.
func renderMarketingImage(layout: MarketingLayout, content: MarketingContent) async throws -> RenderResult {
    try await MarketingRenderer.renderMarketingImage(layout: layout, content: content, options: RenderOptions())
}

/// Straight (not premultiplied) sRGB color, 0...1.
struct TestColor {
    var red, green, blue, alpha: Double

    init(srgbRed red: Double, green: Double, blue: Double, alpha: Double) {
        self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }

    init(gray: Double, alpha: Double) {
        self.init(srgbRed: gray, green: gray, blue: gray, alpha: alpha)
    }
}

/// A tiny drawing context for building test images, with CoreGraphics' conventions:
/// bottom-left origin, `fill` blends source-over, `clear` makes pixels transparent.
final class TestContext {
    let width: Int
    let height: Int
    private(set) var image: RasterImage
    private var color = TestColor(gray: 0, alpha: 1)

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        image = RasterImage(width: width, height: height)
    }

    func setFillColor(_ color: TestColor) { self.color = color }

    func fill(_ rect: CGRect) { paint(rect) { _, _ in true } }

    func fillEllipse(in rect: CGRect) {
        paint(rect) { x, y in
            let dx = (x - rect.midX) / (rect.width / 2), dy = (y - rect.midY) / (rect.height / 2)
            return dx * dx + dy * dy <= 1
        }
    }

    func clear(_ rect: CGRect) {
        forEachPixel(in: rect) { offset, _, _ in
            for channel in 0..<4 { image.pixels[offset + channel] = 0 }
        }
    }

    /// PNG data of the current image.
    func pngData() -> Data { try! ImageCodec.encodePNG(image) }

    /// Blends the fill color into pixels whose center is in `rect` and passes `inside`
    /// (coordinates with a bottom-left origin).
    private func paint(_ rect: CGRect, inside: (Double, Double) -> Bool) {
        let alpha = color.alpha
        let source = [color.red * alpha, color.green * alpha, color.blue * alpha, alpha].map { $0 * 255 }
        forEachPixel(in: rect) { offset, x, y in
            guard inside(x, y) else { return }
            for channel in 0..<4 {
                let destination = Double(image.pixels[offset + channel])
                image.pixels[offset + channel] = UInt8((source[channel] + destination * (1 - alpha)).rounded())
            }
        }
    }

    private func forEachPixel(in rect: CGRect, _ body: (Int, Double, Double) -> Void) {
        for row in 0..<height {
            let y = Double(height - 1 - row) + 0.5 // bottom-left origin
            guard y >= rect.minY && y < rect.maxY else { continue }
            for column in 0..<width {
                let x = Double(column) + 0.5
                guard x >= rect.minX && x < rect.maxX else { continue }
                body((row * width + column) * 4, x, y)
            }
        }
    }
}

/// Opaque PNG; `draw` gets a black canvas (bottom-left origin).
func png(width: Int, height: Int, draw: (TestContext) -> Void) -> Data {
    let context = TestContext(width: width, height: height)
    context.setFillColor(TestColor(gray: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    draw(context)
    return context.pngData()
}

/// PNG with an alpha channel; `draw` gets a fully transparent canvas (bottom-left origin).
func alphaPNG(width: Int, height: Int, draw: (TestContext) -> Void) -> Data {
    let context = TestContext(width: width, height: height)
    draw(context)
    return context.pngData()
}

func solidPNG(width: Int, height: Int, red: Double, green: Double, blue: Double) -> Data {
    png(width: width, height: height) { context in
        context.setFillColor(TestColor(srgbRed: red, green: green, blue: blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }
}

func fill(_ context: TestContext, _ rect: CGRect, _ r: Double, _ g: Double, _ b: Double) {
    context.setFillColor(TestColor(srgbRed: r, green: g, blue: b, alpha: 1))
    context.fill(rect)
}

/// Decodes JPEG output and reads a pixel (top-left coordinates) as 0...255 RGB.
struct DecodedImage {
    let width: Int
    let height: Int
    private let image: RasterImage

    init(_ data: Data) throws {
        // JPEG files start with the SOI marker.
        guard data.count > 2, data[data.startIndex] == 0xFF, data[data.startIndex + 1] == 0xD8 else {
            throw MarketingRenderError.renderFailed("output is not a JPEG")
        }
        image = try ImageCodec.decode(data, from: "output")
        width = image.width
        height = image.height
    }

    func pixel(x: Int, y: Int) -> (r: Int, g: Int, b: Int) {
        let offset = (y * width + x) * 4 // JPEG output is opaque, so premultiplied == straight
        return (Int(image.pixels[offset]), Int(image.pixels[offset + 1]), Int(image.pixels[offset + 2]))
    }
}
