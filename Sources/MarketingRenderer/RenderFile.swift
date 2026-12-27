#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

public struct RenderFileResult: Sendable {
    /// The image that was written.
    public let outputURL: URL
    public let warnings: [RenderWarning]
    /// Color used for each drawn text field ("header", "tags", "footer").
    public let textColors: [String: RGBColor]
}

/// Renders a marketing image from files and writes it as JPEG or PNG: the whole flow a command
/// needs, so a caller only passes its options through.
///
/// - Parameters:
///   - layout: Layout JSON as a file path, `file://` URL or http(s) URL.
///   - content: Path to the content JSON. Relative image paths in it are resolved against
///     its folder.
///   - output: Output path. nil writes `<content name>-<layout name>.jpg` (`.png` for PNG)
///     next to the content file. Missing folders are created.
///   - font: Font file as a path (relative to the current folder) or URL. nil uses the
///     system font.
///   - fallbackFonts: Fonts for characters the main font lacks, tried in order. Empty uses
///     the system's color emoji font.
///   - fonts: Extra fonts by name, for spans (`font`) and layout slots (`font.name`).
///   - textColor: Hex color for every text; nil picks dark gray or white per text.
///   - quality: JPEG quality, 0...1 (ignored for PNG).
///   - format: JPEG, or PNG (RGB, or RGBA when `bg_color` has transparency).
///   - rightToLeft: Lays out texts right-to-left.
/// - Returns: Where the image was written, and the warnings (not printed; the caller decides).
public func renderMarketingImage(
    layout: String,
    content: String,
    output: String? = nil,
    font: String? = nil,
    fallbackFonts: [String] = [],
    fonts: [String: String] = [:],
    textColor: String? = nil,
    quality: Double = 0.9,
    format: MarketingImageFormat = .jpeg,
    rightToLeft: Bool = false
) async throws -> RenderFileResult {
    guard (0...1).contains(quality) else { throw MarketingRenderError.invalidQuality(quality) }

    // Layout first: an invalid layout is reported before any image download.
    let definition = try await MarketingLayout.load(from: layout)

    let contentURL = URL(fileURLWithPath: expandingTilde(content))
    guard let contentData = FileManager.default.contents(atPath: contentURL.path) else {
        throw MarketingRenderError.contentNotFound(contentURL.path)
    }
    let marketingContent = try MarketingContent.decode(from: contentData)
    let baseDirectory = contentURL.deletingLastPathComponent()

    let outputURL: URL
    if let output, !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        outputURL = URL(fileURLWithPath: expandingTilde(output))
    } else {
        let contentName = contentURL.deletingPathExtension().lastPathComponent
        outputURL = baseDirectory.appendingPathComponent("\(contentName)-\(layoutName(layout)).\(format.fileExtension)")
    }

    let options = RenderOptions(
        font: font.map(fontPath), fallbackFonts: fallbackFonts.map(fontPath), fonts: fonts.mapValues(fontPath),
        textColor: textColor, jpegQuality: quality, format: format, baseDirectory: baseDirectory, rightToLeft: rightToLeft
    )
    let result = try await renderMarketingImage(layout: definition, content: marketingContent, options: options)
    do {
        try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try result.imageData.write(to: outputURL)
    } catch {
        throw MarketingRenderError.outputWriteFailed(path: outputURL.path, reason: error.localizedDescription)
    }
    return RenderFileResult(outputURL: outputURL, warnings: result.warnings, textColors: result.textColors)
}

/// File name of the layout without extension, for paths and URLs alike.
func layoutName(_ source: String) -> String {
    let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.contains("://"), let url = URL(string: trimmed) {
        return url.deletingPathExtension().lastPathComponent
    }
    return URL(fileURLWithPath: expandingTilde(trimmed)).deletingPathExtension().lastPathComponent
}

/// Font paths given by the caller are relative to the current folder (not the content
/// file's); URLs, `data:` URLs and base64 pass through.
func fontPath(_ value: String) -> String {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty || trimmed.contains("://") || trimmed.lowercased().hasPrefix("data:") { return trimmed }
    let path = expandingTilde(trimmed)
    let url = path.hasPrefix("/")
        ? URL(fileURLWithPath: path)
        : URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(path)
    // Raw base64 (not an existing file) passes through unchanged.
    return FileManager.default.fileExists(atPath: url.path) ? url.standardizedFileURL.path : trimmed
}

/// `~` and `~/…` become the home folder. WebAssembly has no home folder, so paths stay as they are there.
func expandingTilde(_ path: String) -> String {
    #if os(WASI)
    return path
    #else
    return (path as NSString).expandingTildeInPath
    #endif
}
