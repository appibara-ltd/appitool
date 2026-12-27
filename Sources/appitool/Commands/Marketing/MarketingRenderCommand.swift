import ArgumentParser
import Foundation
import MarketingRenderer
import Rainbow

/// Renders one marketing image as JPEG or PNG with `renderMarketingImage(layout:content:...)`.
struct MarketingRenderCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "render",
        abstract: "Render one marketing image as JPEG or PNG.",
        discussion: """
        Relative image paths in the content JSON are resolved against the content file's folder;
        relative font paths against the current folder.

        Examples:
          appitool marketing render --layout layouts/large-header.json --content promo.json --font Roboto.ttf -o out.jpg
          appitool marketing render --layout https://example.com/layouts/7.json --content promo.json --font https://example.com/Inter.ttf
          appitool marketing render --layout layout.json --content arabic.json --font Roboto.ttf --fallback-font NotoSansArabic.ttf --rtl
          appitool marketing render --layout layout.json --content promo.json --font Inter.ttf --named-font accent=Playfair-Italic.ttf
          appitool marketing render --layout header.json --content header.json --font Roboto.ttf --format png
        """
    )

    @Option(name: .long, help: "Layout JSON (canvas, slots, fonts) as a file path, file:// URL or http(s) URL.")
    var layout: String

    @Option(name: .long, help: "Content JSON (size, texts, images, colors) as a file path.")
    var content: String

    @Option(name: .shortAndLong, help: "Output path. Defaults to <content name>-<layout name>.jpg (.png with --format png) next to the content file.")
    var output: String?

    @Option(name: .long, help: "Font file (.ttf/.otf) as a path or http(s) URL. Variable fonts follow the layout's weights. Defaults to the system font (San Francisco on macOS, Noto Sans or DejaVu Sans on Linux).")
    var font: String?

    @Option(name: .long, help: "Font for characters the main font lacks (e.g. Arabic, CJK, emoji). Repeat to add more; tried in order. Defaults to the system's color emoji font, if installed.")
    var fallbackFont: [String] = []

    @Option(name: .long, help: ArgumentHelp(
        "Extra font as <name>=<font file or URL>, for text spans (\"font\") and layouts (\"font.name\"). Repeat to add more. The name main is reserved for --font.",
        valueName: "name=font"
    ))
    var namedFont: [String] = []

    @Option(name: .long, help: "Text color as hex (e.g. #333333) for every text. Defaults to dark gray or white per text, picked from the pixels behind it.")
    var textColor: String?

    @Option(name: .long, help: "JPEG quality between 0 and 1. Ignored for PNG.")
    var quality: Double = 0.9

    @Option(name: .long, help: "Output format: jpeg or png. PNG has no alpha channel unless bg_color has transparency (#RRGGBBAA or \"transparent\"), which JPEG can't store.")
    var format: MarketingImageFormat = .jpeg

    @Flag(name: .long, help: "Lay out texts right-to-left (right-aligned, tags from the right edge), e.g. for Arabic or Hebrew.")
    var rtl = false

    func validate() throws {
        guard (0...1).contains(quality) else {
            throw ValidationError("--quality must be between 0 and 1, got \(quality).")
        }
        _ = try Self.namedFonts(namedFont)
    }

    /// `accent=Playfair-Italic.ttf` entries as name → font source (split at the first "=").
    static func namedFonts(_ values: [String]) throws -> [String: String] {
        var fonts: [String: String] = [:]
        for value in values {
            let parts = value.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
                throw ValidationError("--named-font must be <name>=<font file or URL>, got \"\(value)\".")
            }
            guard parts[0] != "main" else {
                throw ValidationError("--named-font can't be called main: that is the main font (--font).")
            }
            guard fonts.updateValue(parts[1], forKey: parts[0]) == nil else {
                throw ValidationError("--named-font \(parts[0]) is given twice.")
            }
        }
        return fonts
    }

    func execute() async throws {
        Log("🔄 Rendering \(content) with layout \(layout)...")
        let result = try await renderMarketingImage(
            layout: layout, content: content, output: output, font: font, fallbackFonts: fallbackFont, fonts: Self.namedFonts(namedFont),
            textColor: textColor, quality: quality, format: format, rightToLeft: rtl
        )
        for warning in result.warnings {
            Log("🟡 \(warning)".yellow)
        }
        Log("🟢 Marketing image saved to: \(result.outputURL.path)".green)
    }
}

extension MarketingImageFormat: ExpressibleByArgument {}
