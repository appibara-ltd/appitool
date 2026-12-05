#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

public struct RenderOptions: Sendable {
    /// Font file: path, `file://` or http(s) URL, `data:` URL or base64 (TrueType or
    /// OpenType, static or variable). Variable fonts follow the layout weights through
    /// their `wght` axis. nil (or blank) uses the system font: San Francisco on macOS,
    /// Noto Sans or DejaVu Sans on Linux; rendering fails if none is installed.
    public var font: String?
    /// Fonts tried in order for characters the main font doesn't have (e.g. Arabic, CJK).
    /// When empty, the system's color emoji font (Apple Color Emoji on macOS, Noto Color
    /// Emoji on Linux) is the fallback, if installed.
    public var fallbackFonts: [String]
    /// Text color as hex for every text. nil picks dark gray or white per text from the
    /// pixels behind it (background color, background image and screenshot).
    public var textColor: String?
    /// JPEG quality, 0...1.
    public var jpegQuality: Double
    /// Directory that relative image paths are resolved against (e.g. the content file's folder).
    public var baseDirectory: URL?
    /// Lays out header, footer and tags right-to-left (right-aligned, tags placed from the
    /// right edge). The text's language is not inspected; the caller decides.
    public var rightToLeft: Bool

    public init(
        font: String? = nil,
        fallbackFonts: [String] = [],
        textColor: String? = nil,
        jpegQuality: Double = 0.9,
        baseDirectory: URL? = nil,
        rightToLeft: Bool = false
    ) {
        self.font = font
        self.fallbackFonts = fallbackFonts
        self.textColor = textColor
        self.jpegQuality = jpegQuality
        self.baseDirectory = baseDirectory
        self.rightToLeft = rightToLeft
    }
}

public enum RenderWarning: Equatable, Sendable, CustomStringConvertible {
    /// The text didn't fit even at the minimum font size and was cut with "…".
    case textTruncated(field: String)
    /// Only `drawn` of `total` tags fit on one line.
    case tagsDropped(drawn: Int, total: Int)
    /// The output aspect ratio is far from the layout canvas it was designed for.
    case unusualAspectRatio(width: Int, height: Int)
    /// Neither dark gray nor white reaches the minimum contrast over a busy area behind the text.
    case lowContrast(field: String, contrast: Double)
    /// The content has more images than the layout has image slots; only the first `slots` were drawn.
    case imagesDropped(slots: Int, total: Int)
    /// The font is static (no `wght` axis), so the layout's weights could not be applied.
    case fontWeightUnsupported(weights: [String])
    /// None of the fonts has these characters; they were drawn as the font's missing-glyph box.
    case missingGlyphs(field: String, characters: String)

    public var description: String {
        switch self {
        case .textTruncated(let field):
            return "\(field) is too long for its slot and was truncated with \"…\"."
        case .tagsDropped(let drawn, let total):
            return "Only \(drawn) of \(total) tags fit on one line; the rest were not drawn."
        case .unusualAspectRatio(let width, let height):
            return "Size \(width)x\(height) has a very different aspect ratio from the layout canvas; the layout may look off."
        case .lowContrast(let field, let contrast):
            let rounded = (contrast * 10).rounded() / 10
            return "\(field) may be hard to read: best contrast over the area behind it is \(rounded) (3.0 recommended). Use a calmer background area or --text-color."
        case .imagesDropped(let slots, let total):
            return "The content has \(total) images but the layout has only \(slots) image slots; the rest were not drawn."
        case .fontWeightUnsupported(let weights):
            return "The font has no weight axis, so the layout weights (\(weights.joined(separator: ", "))) are not applied. Use a variable font to get them."
        case .missingGlyphs(let field, let characters):
            return "\(field) has characters the font can't draw: \(characters). Add a font that has them with --fallback-font."
        }
    }
}

public struct RenderResult: Sendable {
    public let jpegData: Data
    public let warnings: [RenderWarning]
    /// Color used for each drawn text field ("header", "tags", "footer").
    public let textColors: [String: RGBColor]
}

/// Renders a marketing image as JPEG with a layout loaded by `MarketingLayout.load(from:)`
/// (or decoded with `MarketingLayout.decode(from:)`).
///
/// Loads the screenshot, background, bezel and laurel images (URL, path, data URL or base64),
/// so it may hit the network.
public func renderMarketingImage(
    layout: MarketingLayout,
    content: MarketingContent,
    options: RenderOptions
) async throws -> RenderResult {
    // Validate everything cheap before a possible download.
    let prepared = try PreparedRender(layout: layout, content: content, options: options)
    // Only images that have a slot are loaded.
    let sources = content.images.prefix(layout.images.count).map(\.path)
    async let fonts = FontProvider.load(options.font, fallbacks: options.fallbackFonts, baseDirectory: options.baseDirectory)
    async let screenshots = loadAll(sources, baseDirectory: options.baseDirectory)
    async let background = ImageLoader.load(content.bgImage.path, baseDirectory: options.baseDirectory)
    async let bezelImage = ImageLoader.load(content.bezel.path, baseDirectory: options.baseDirectory)
    async let leadingLaurel = prepared.needsLaurel ? ImageLoader.load(content.laurel.leading, baseDirectory: options.baseDirectory) : nil
    async let trailingLaurel = prepared.needsLaurel ? ImageLoader.load(content.laurel.trailing, baseDirectory: options.baseDirectory) : nil
    let bezel = try await bezelImage.map { try BezelGeometry.analyze($0, source: content.bezel.path) }
    var laurel: LaurelArt?
    if let leading = try await leadingLaurel, let trailing = try await trailingLaurel {
        laurel = LaurelArt(leading: leading, trailing: trailing)
    }
    return try prepared.render(
        fonts: try await fonts, background: try await background, screenshots: try await screenshots, bezel: bezel, laurel: laurel
    )
}

/// Loads every source concurrently, keeping their order (nil for empty sources).
private func loadAll(_ sources: [String], baseDirectory: URL?) async throws -> [RasterImage?] {
    try await withThrowingTaskGroup(of: (Int, RasterImage?).self) { group in
        for (index, source) in sources.enumerated() {
            group.addTask { (index, try await ImageLoader.load(source, baseDirectory: baseDirectory)) }
        }
        var images = [RasterImage?](repeating: nil, count: sources.count)
        for try await (index, image) in group { images[index] = image }
        return images
    }
}

/// Validated inputs, ready to draw.
struct PreparedRender {
    let layout: MarketingLayout
    let content: MarketingContent
    let metrics: LayoutMetrics
    let bgColor: RGBColor
    /// Fixed text color from the options; nil means pick per text.
    let fixedTextColor: RGBColor?
    let jpegQuality: Double
    let rightToLeft: Bool
    /// Non-empty tags with the layout defaults filled in.
    let tags: [(text: String, style: TagStyle, maxLines: Int)]
    var needsLaurel: Bool { tags.contains { $0.style == .laurel } }

    init(layout: MarketingLayout, content: MarketingContent, options: RenderOptions) throws {
        try layout.validate()
        let range = RenderLimits.minDimension...RenderLimits.maxDimension
        guard range.contains(content.width), range.contains(content.height) else {
            throw MarketingRenderError.invalidSize(width: content.width, height: content.height)
        }
        let bgHex = content.bgColor.trimmingCharacters(in: .whitespacesAndNewlines)
        bgColor = bgHex.isEmpty ? .white : try RGBColor(hex: bgHex)
        if let hex = options.textColor?.trimmingCharacters(in: .whitespacesAndNewlines), !hex.isEmpty {
            fixedTextColor = try RGBColor(hex: hex)
        } else {
            fixedTextColor = nil
        }
        guard content.bgImage.offsetX.isFinite, content.bgImage.offsetY.isFinite else {
            throw MarketingRenderError.invalidContent("bg_image offsets must be finite numbers")
        }
        guard (0...1).contains(content.bgImage.opacity) else {
            throw MarketingRenderError.invalidContent("bg_image.opacity must be between 0 and 1, got \(content.bgImage.opacity)")
        }
        for (index, image) in content.images.enumerated() {
            guard image.offsetX.isFinite, image.offsetY.isFinite else {
                throw MarketingRenderError.invalidContent("images[\(index)] offsets must be finite numbers")
            }
            guard (0...1).contains(image.opacity) else {
                throw MarketingRenderError.invalidContent("images[\(index)].opacity must be between 0 and 1, got \(image.opacity)")
            }
        }
        for (index, tag) in content.tags.enumerated() where tag.maxLines < 0 {
            throw MarketingRenderError.invalidContent("tags[\(index)].max_lines must not be negative (0 = layout default)")
        }
        tags = content.tags
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { ($0.text, $0.style ?? layout.tags.style, $0.maxLines > 0 ? $0.maxLines : layout.tags.maxLines) }
        if tags.contains(where: { $0.style == .laurel }) {
            let missing = [("laurel.leading", content.laurel.leading), ("laurel.trailing", content.laurel.trailing)]
                .filter { $0.1.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .map(\.0)
            if !missing.isEmpty {
                throw MarketingRenderError.invalidContent("some tags use the laurel style but \(missing.joined(separator: " and ")) is empty")
            }
        }
        let hasFont = !(options.font ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasFont || FontProvider.systemFontFace != nil else {
            throw MarketingRenderError.fontRequired
        }
        jpegQuality = min(1, max(0, options.jpegQuality))
        rightToLeft = options.rightToLeft
        self.layout = layout
        self.content = content
        metrics = LayoutMetrics(canvas: layout.canvas, width: Double(content.width), height: Double(content.height))
    }

    /// `screenshots[i]` is the loaded `content.images[i]` (nil when its path is empty).
    func render(
        fonts: FontProvider, background: RasterImage?, screenshots: [RasterImage?],
        bezel: BezelGeometry? = nil, laurel: LaurelArt? = nil
    ) throws -> RenderResult {
        let canvas = Canvas(width: content.width, height: content.height)

        var warnings: [RenderWarning] = []
        if !(0.85...1.75).contains(metrics.aspectDeviation) {
            warnings.append(.unusualAspectRatio(width: content.width, height: content.height))
        }
        if content.images.count > layout.images.count {
            warnings.append(.imagesDropped(slots: layout.images.count, total: content.images.count))
        }

        // 1. Background color, 2. background image over it (blended by its opacity), 3. screenshot
        canvas.fill(bgColor)
        if let background, content.bgImage.opacity > 0 {
            canvas.draw(
                background,
                transform: .mapping(size: background.size, to: backgroundRect(for: background)),
                opacity: content.bgImage.opacity
            )
        }
        // 4. Screenshots in list order (later ones on top). With a bezel: screenshot clipped
        //    to the bezel's screen area, then the bezel over it, faded together by the opacity.
        for (index, screenshot) in screenshots.enumerated() {
            guard let screenshot, index < layout.images.count else { continue }
            let item = content.images[index]
            guard item.opacity > 0 else { continue }
            let slot = layout.images[index]
            let phone = bezel.map { phoneLayout(bezel: $0, screenshot: screenshot, slot: slot, item: item) }
            let plainRect = screenshotRect(for: screenshot, slot: slot, item: item)
            // Rotate the whole device around its anchor point (on the bezel frame, or the screenshot).
            var rotation = Transform2D.identity
            if slot.rotation.degree % 360 != 0 {
                let device = phone?.bezel ?? plainRect
                let pivot = CGPoint(
                    x: device.minX + device.width * slot.rotation.anchor.horizontal,
                    y: device.minY + device.height * slot.rotation.anchor.vertical
                )
                rotation = .rotation(degrees: Double(slot.rotation.degree), around: pivot)
            }
            // Below full opacity the device is drawn on its own layer first, so the screenshot
            // doesn't show through the bezel when both are faded.
            let target = item.opacity < 1 ? Canvas(width: canvas.width, height: canvas.height) : canvas
            if let bezel, let phone {
                let frame = Transform2D.mapping(size: bezel.image.size, to: phone.bezel).then(rotation)
                target.draw(
                    screenshot,
                    transform: .mapping(size: screenshot.size, to: phone.screenshot).then(rotation),
                    mask: (bezel.screenMask, frame)
                )
                target.draw(bezel.image, transform: frame)
            } else {
                target.draw(screenshot, transform: .mapping(size: screenshot.size, to: plainRect).then(rotation))
            }
            if target !== canvas { canvas.composite(target, opacity: item.opacity) }
        }

        // 5. Texts: lay out all of them first, then pick colors from the pixels behind
        //    them (before any text is drawn), then draw.
        let header = layoutText(content.header, slot: layout.header, fonts: fonts)
        let footer = layoutText(content.footer, slot: layout.footer, fonts: fonts)
        let tags = layoutTags(fonts: fonts, laurel: laurel)
        if header?.block.truncated == true { warnings.append(.textTruncated(field: "header")) }
        if let dropped = tags?.dropped { warnings.append(dropped) }
        if footer?.block.truncated == true { warnings.append(.textTruncated(field: "footer")) }
        warnings += fontWarnings(fonts: fonts, missing: [
            ("header", header?.block.missingCharacters ?? []),
            ("tags", tags?.missingCharacters ?? []),
            ("footer", footer?.block.missingCharacters ?? []),
        ])

        var colors: [String: RGBColor] = [:]
        func color(for field: String, area: CGRect) -> RGBColor {
            let chosen: RGBColor
            if let fixedTextColor {
                chosen = fixedTextColor
            } else if let choice = TextColorPicker.pick(in: canvas, rect: area) {
                chosen = choice.color
                if choice.contrast < TextColorPicker.minimumReadableContrast {
                    warnings.append(.lowContrast(field: field, contrast: choice.contrast))
                }
            } else {
                chosen = bgColor.readableTextColor
            }
            colors[field] = chosen
            return chosen
        }
        let headerColor = header.map { color(for: "header", area: $0.block.bounds(in: $0.box)) }
        let tagsColor = tags.flatMap { $0.items.isEmpty ? nil : color(for: "tags", area: $0.bounds) }
        let footerColor = footer.map { color(for: "footer", area: $0.block.bounds(in: $0.box)) }

        if let header, let headerColor {
            header.block.draw(in: canvas, box: header.box, color: headerColor)
        }
        if let tags, let tagsColor {
            tags.draw(in: canvas, color: tagsColor, laurel: laurel)
        }
        if let footer, let footerColor {
            footer.block.draw(in: canvas, box: footer.box, color: footerColor)
        }

        let jpeg = try ImageCodec.encodeJPEG(canvas.image, quality: jpegQuality)
        return RenderResult(jpegData: jpeg, warnings: warnings, textColors: colors)
    }

    /// Static fonts can't follow the layout weights; characters no font has are reported per field.
    private func fontWarnings(fonts: FontProvider, missing: [(String, Set<Character>)]) -> [RenderWarning] {
        var warnings: [RenderWarning] = []
        if !fonts.supportsWeight {
            var weights: [FontWeight] = []
            if !content.header.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { weights.append(layout.header.font.weight) }
            if !tags.isEmpty { weights.append(layout.tags.font.weight) }
            if !content.footer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { weights.append(layout.footer.font.weight) }
            var seen = Set<Int>()
            let distinct = weights.filter { seen.insert($0.axisValue).inserted }
            // A single weight may simply be the static font's own weight.
            if distinct.count > 1 { warnings.append(.fontWeightUnsupported(weights: distinct.map(\.rawValue))) }
        }
        for (field, characters) in missing where !characters.isEmpty {
            warnings.append(.missingGlyphs(field: field, characters: String(characters.sorted())))
        }
        return warnings
    }

    // MARK: - Images

    /// Background image rectangle in top-left coordinates.
    ///
    /// An image at least as large as the canvas is drawn at its own pixel size and cropped.
    /// A smaller image (in either dimension) is scaled up, keeping its aspect ratio, just
    /// enough to cover the whole canvas; it is never scaled down. Then the `position` point
    /// of the image sits on the same point of the canvas and the offsets shift it
    /// (positive x → right, positive y → down).
    func backgroundRect(for image: RasterImage) -> CGRect {
        let scale = max(1, metrics.width / Double(image.width), metrics.height / Double(image.height))
        let width = Double(image.width) * scale, height = Double(image.height) * scale
        let position = content.bgImage.position
        let x = (metrics.width - width) * position.horizontal + content.bgImage.offsetX
        let y = (metrics.height - height) * position.vertical + content.bgImage.offsetY
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Screenshot rectangle in top-left coordinates (no bezel).
    func screenshotRect(for image: RasterImage, slot: MarketingLayout.ImageSlot, item: ScreenshotImage) -> CGRect {
        imageSlot(slot, aspect: Double(image.height) / Double(image.width), item: item)
    }

    /// The layout's image slot for content with the given height/width ratio: slot width,
    /// with its `anchor` point at the layout's (`x`, `y`), then shifted by the content's offsets
    /// (output pixels).
    func imageSlot(_ slot: MarketingLayout.ImageSlot, aspect: Double, item: ScreenshotImage) -> CGRect {
        let width = slot.width * metrics.uniformScale
        let height = width * aspect
        let x = slot.x * metrics.scaleX - width * slot.anchor.horizontal + item.offsetX
        let y = slot.y * metrics.scaleY - height * slot.anchor.vertical + item.offsetY
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Bezel and screenshot placement (top-left coordinates).
    ///
    /// The bezel is scaled so its screen area is exactly as wide as the image slot, and the
    /// screen area's center sits on the slot's center. The slot uses the screen area's
    /// aspect ratio, so the phone's position doesn't depend on the screenshot. The
    /// screenshot keeps its aspect ratio and is scaled from that center just enough to
    /// cover the whole screen area; whatever falls outside it is clipped by the mask.
    func phoneLayout(
        bezel: BezelGeometry, screenshot: RasterImage, slot imageSlot: MarketingLayout.ImageSlot, item: ScreenshotImage
    ) -> (bezel: CGRect, screen: CGRect, screenshot: CGRect) {
        let slot = self.imageSlot(imageSlot, aspect: bezel.screen.height / bezel.screen.width, item: item)
        let scale = slot.width / bezel.screen.width
        let screen = CGRect(
            x: slot.midX - bezel.screen.width * scale / 2,
            y: slot.midY - bezel.screen.height * scale / 2,
            width: bezel.screen.width * scale,
            height: bezel.screen.height * scale
        )
        let frame = CGRect(
            x: screen.minX - bezel.screen.minX * scale,
            y: screen.minY - bezel.screen.minY * scale,
            width: Double(bezel.image.width) * scale,
            height: Double(bezel.image.height) * scale
        )
        let cover = max(screen.width / Double(screenshot.width), screen.height / Double(screenshot.height))
        let size = CGSize(width: Double(screenshot.width) * cover, height: Double(screenshot.height) * cover)
        let screenshotRect = CGRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2, width: size.width, height: size.height)
        return (frame, screen, screenshotRect)
    }

    // MARK: - Text layout

    private func layoutText(_ text: String, slot: MarketingLayout.TextSlot, fonts: FontProvider) -> (block: TextBlock, box: CGRect)? {
        let box = metrics.rect(slot.frame)
        guard let block = TextLayout.fit(
            text,
            in: box,
            maxSize: slot.font.maxSize * metrics.uniformScale,
            minSize: slot.font.minSize * metrics.uniformScale,
            lineHeight: slot.lineHeight,
            maxLines: slot.maxLines,
            weight: slot.font.weight,
            fonts: fonts,
            rightToLeft: rightToLeft
        ) else { return nil }
        return (block, box)
    }

    /// Measures every tag and places as many as fit on one row.
    func layoutTags(fonts: FontProvider, laurel: LaurelArt?) -> TagRow? {
        guard !tags.isEmpty else { return nil }
        let slot = layout.tags
        let box = metrics.rect(slot.frame)
        let badges = tags.compactMap { tag in
            TagBadge.measure(
                text: tag.text, style: tag.style, maxLines: tag.maxLines, maxHeight: box.height,
                fontSize: slot.font.size * metrics.uniformScale, weight: slot.font.weight,
                fonts: fonts, laurel: laurel, rightToLeft: rightToLeft
            )
        }
        return TagRow.layout(badges, in: box, minGap: slot.minGap * metrics.uniformScale, distribution: slot.distribution, rightToLeft: rightToLeft)
    }
}
