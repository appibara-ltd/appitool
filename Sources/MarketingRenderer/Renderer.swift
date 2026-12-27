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
    /// Extra fonts by name (same sources as `font`), used by text spans (`font`) and layout
    /// slots (`font.name`). "main" is reserved for the main font.
    public var fonts: [String: String]
    /// Text color as hex for every text. nil picks dark gray or white per text from the
    /// pixels behind it (background color, background image and screenshot).
    public var textColor: String?
    /// JPEG quality, 0...1.
    public var jpegQuality: Double
    /// Output format. JPEG needs an opaque `bg_color`.
    public var format: MarketingImageFormat
    /// Directory that relative image paths are resolved against (e.g. the content file's folder).
    public var baseDirectory: URL?
    /// Lays out header, footer and tags right-to-left (right-aligned, tags placed from the
    /// right edge). The text's language is not inspected; the caller decides.
    public var rightToLeft: Bool
    /// Image and font bytes by name: an image path or font source equal to a key uses these
    /// bytes instead of a file, URL or base64 (e.g. the WebAssembly module, which has no
    /// file system).
    public var files: [String: Data]
    /// Keeps decoded images and loaded fonts for the next render with the same `cache`.
    /// nil decodes everything on every render.
    public var cache: RenderCache?
    /// Gives the pixels instead of a file: `RenderResult.imageData` is then straight RGBA, 4
    /// bytes per pixel, rows from the top, in the content's size. For showing the image right
    /// away; `format` still decides whether the background may be transparent.
    public var rawPixels: Bool

    public init(
        font: String? = nil,
        fallbackFonts: [String] = [],
        fonts: [String: String] = [:],
        textColor: String? = nil,
        jpegQuality: Double = 0.9,
        format: MarketingImageFormat = .jpeg,
        baseDirectory: URL? = nil,
        rightToLeft: Bool = false,
        files: [String: Data] = [:],
        cache: RenderCache? = nil,
        rawPixels: Bool = false
    ) {
        self.font = font
        self.fallbackFonts = fallbackFonts
        self.fonts = fonts
        self.textColor = textColor
        self.jpegQuality = jpegQuality
        self.format = format
        self.baseDirectory = baseDirectory
        self.rightToLeft = rightToLeft
        self.files = files
        self.cache = cache
        self.rawPixels = rawPixels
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
    /// A named font is static, so these weights could not be applied to the text using it.
    case namedFontWeightUnsupported(font: String, weights: [String])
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
        case .namedFontWeightUnsupported(let font, let weights):
            return "The font \"\(font)\" has no weight axis, so its text keeps the font's own weight (\(weights.joined(separator: ", ")) not applied). Use a variable font to get other weights."
        case .missingGlyphs(let field, let characters):
            return "\(field) has characters the font can't draw: \(characters). Add a font that has them with --fallback-font."
        }
    }
}

public struct RenderResult: Sendable {
    /// The encoded image, in `format` (or its pixels, see `RenderOptions.rawPixels`).
    public let imageData: Data
    public let format: MarketingImageFormat
    public let warnings: [RenderWarning]
    /// Color used for each drawn text field ("header", "tags", "footer").
    public let textColors: [String: RGBColor]
    /// Time spent per stage, in the order the stages first ran.
    public internal(set) var timings: [RenderTiming] = []
}

/// Renders a marketing image (JPEG or PNG, see `RenderOptions.format`) with a layout loaded by `MarketingLayout.load(from:)`
/// (or decoded with `MarketingLayout.decode(from:)`).
///
/// Loads the screenshot, background, bezel and laurel images (URL, path, data URL or base64),
/// so it may hit the network.
public func renderMarketingImage(
    layout: MarketingLayout,
    content: MarketingContent,
    options: RenderOptions
) async throws -> RenderResult {
    try await renderMarketingImage(layout: layout, content: content, options: options, fonts: nil)
}

/// `fonts`, when given, replaces the fonts of `options` (already loaded, e.g. shared by a batch).
func renderMarketingImage(
    layout: MarketingLayout,
    content: MarketingContent,
    options: RenderOptions,
    fonts loadedFonts: FontProvider?
) async throws -> RenderResult {
    let timer = StageTimer()
    var result = try await StageTimer.$current.withValue(timer) {
        try await render(layout: layout, content: content, options: options, fonts: loadedFonts, timer: timer)
    }
    result.timings = timer.timings
    return result
}

private func render(
    layout: MarketingLayout, content: MarketingContent, options: RenderOptions, fonts loadedFonts: FontProvider?, timer: StageTimer
) async throws -> RenderResult {
    let loadStart = timer.now
    // Validate everything cheap before a possible download.
    let prepared = try PreparedRender(layout: layout, content: content, options: options)
    // Only images that have a slot are loaded.
    let sources = content.images.prefix(layout.images.count).map(\.path)
    async let fonts = fontsForRender(loadedFonts, options: options)
    async let screenshots = loadAll(sources, options: options)
    async let background = ImageLoader.load(content.bgImage.path, baseDirectory: options.baseDirectory, files: options.files, cache: options.cache)
    // Each distinct frame is loaded and analyzed once, however many images use it. The
    // content's bezel is checked even when no image uses it, so a broken frame is reported.
    let contentBezel = content.bezel.path.trimmingCharacters(in: .whitespacesAndNewlines)
    let bezelSources = Array(Set(prepared.bezelSources.compactMap { $0 } + (contentBezel.isEmpty ? [] : [contentBezel]))).sorted()
    async let bezelImages = loadAllWithData(bezelSources, options: options)
    async let leadingLaurel = prepared.needsLaurel ? ImageLoader.load(content.laurel.leading, baseDirectory: options.baseDirectory, files: options.files, cache: options.cache) : nil
    async let trailingLaurel = prepared.needsLaurel ? ImageLoader.load(content.laurel.trailing, baseDirectory: options.baseDirectory, files: options.files, cache: options.cache) : nil
    var bezels: [String: BezelGeometry] = [:]
    for (source, loaded) in zip(bezelSources, try await bezelImages) {
        guard let (image, data) = loaded else { continue }
        if let cache = options.cache {
            bezels[source] = try cache.bezel(for: data) { try BezelGeometry.analyze(image, data: data, source: source) }
        } else {
            bezels[source] = try BezelGeometry.analyze(image, data: data, source: source)
        }
    }
    var laurel: LaurelArt?
    if let leading = try await leadingLaurel, let trailing = try await trailingLaurel {
        laurel = LaurelArt(leading: leading, trailing: trailing)
    }
    let (loadedFontSet, backgroundImage, screenshotImages) = (try await fonts, try await background, try await screenshots)
    timer.record("load images and fonts", since: loadStart)
    return try prepared.render(
        fonts: loadedFontSet, background: backgroundImage, screenshots: screenshotImages, bezels: bezels, laurel: laurel
    )
}

/// The given fonts, or the fonts of `options`, loaded.
private func fontsForRender(_ fonts: FontProvider?, options: RenderOptions) async throws -> FontProvider {
    if let fonts { return fonts }
    return try await FontProvider.load(
        options.font, fallbacks: options.fallbackFonts, named: options.fonts, baseDirectory: options.baseDirectory, files: options.files, cache: options.cache
    )
}

/// Loads every source concurrently, keeping their order (nil for empty sources).
private func loadAll(_ sources: [String], options: RenderOptions) async throws -> [RasterImage?] {
    try await loadAllWithData(sources, options: options).map { $0?.image }
}

/// Like `loadAll`, with the bytes each image was decoded from.
private func loadAllWithData(_ sources: [String], options: RenderOptions) async throws -> [(image: RasterImage, data: Data)?] {
    let baseDirectory = options.baseDirectory, files = options.files, cache = options.cache
    return try await withThrowingTaskGroup(of: (Int, (image: RasterImage, data: Data)?).self) { group in
        for (index, source) in sources.enumerated() {
            group.addTask { (index, try await ImageLoader.loadWithData(source, baseDirectory: baseDirectory, files: files, cache: cache)) }
        }
        var images = [(image: RasterImage, data: Data)?](repeating: nil, count: sources.count)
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
    /// `bg_color` alpha: 1 is opaque, below 1 leaves the canvas (partly) transparent.
    let bgAlpha: Double
    /// `bg_gradient`, nil when it has no stops.
    let gradient: GradientFill?
    /// Fixed text color from the options; nil means pick per text.
    let fixedTextColor: RGBColor?
    let jpegQuality: Double
    let format: MarketingImageFormat
    let rawPixels: Bool
    let rightToLeft: Bool
    /// Keeps blurred shadows between renders (see `RenderOptions.cache`).
    let cache: RenderCache?
    /// Non-empty tags with the layout defaults filled in.
    let tags: [(text: RichText, style: TagStyle, maxLines: Int)]
    /// Frame source of each content image that has a slot and a path (nil: no frame).
    let bezelSources: [String?]
    var needsLaurel: Bool { tags.contains { $0.style == .laurel } }

    init(layout: MarketingLayout, content: MarketingContent, options: RenderOptions) throws {
        try layout.validate()
        let range = RenderLimits.minDimension...RenderLimits.maxDimension
        guard range.contains(content.width), range.contains(content.height) else {
            throw MarketingRenderError.invalidSize(width: content.width, height: content.height)
        }
        let background = try RGBColor.background(content.bgColor)
        bgColor = background.color
        bgAlpha = background.alpha
        if bgAlpha < 1 && options.format == .jpeg {
            throw MarketingRenderError.invalidContent("bg_color \"\(content.bgColor)\" has transparency, which JPEG can't store. Render as PNG (--format png).")
        }
        gradient = try GradientFill(content.bgGradient)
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
            guard image.cornerRadius.isFinite, image.cornerRadius >= 0 else {
                throw MarketingRenderError.invalidContent("images[\(index)].corner_radius must be a number >= 0, got \(image.cornerRadius)")
            }
        }
        try NamedFonts.validate(options.fonts)
        let fontNames = Set(options.fonts.keys)
        for (slot, name) in [("header", layout.header.font.name), ("tags", layout.tags.font.name), ("footer", layout.footer.font.name)] {
            if let name = NamedFonts.name(name), !NamedFonts.isKnown(name, in: fontNames) {
                throw MarketingRenderError.invalidLayout(NamedFonts.unknown(name, field: "\(slot).font.name", known: fontNames))
            }
        }
        try content.header.validate(field: "header", fonts: fontNames)
        try content.footer.validate(field: "footer", fonts: fontNames)
        for (index, tag) in content.tags.enumerated() { try tag.text.validate(field: "tags[\(index)].text", fonts: fontNames) }
        bezelSources = content.images.prefix(layout.images.count).map { image in
            image.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : image.bezelSource(default: content.bezel.path)
        }
        for (index, tag) in content.tags.enumerated() where tag.maxLines < 0 {
            throw MarketingRenderError.invalidContent("tags[\(index)].max_lines must not be negative (0 = layout default)")
        }
        tags = content.tags
            .filter { !$0.text.isBlank }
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
        format = options.format
        rawPixels = options.rawPixels
        rightToLeft = options.rightToLeft
        cache = options.cache
        self.layout = layout
        self.content = content
        metrics = LayoutMetrics(canvas: layout.canvas, width: Double(content.width), height: Double(content.height))
    }

    /// `screenshots[i]` is the loaded `content.images[i]` (nil when its path is empty).
    /// `bezels` holds the analyzed frame of every source in `bezelSources`.
    func render(
        fonts: FontProvider, background: RasterImage?, screenshots: [RasterImage?],
        bezels: [String: BezelGeometry] = [:], laurel: LaurelArt? = nil
    ) throws -> RenderResult {
        var warnings: [RenderWarning] = []
        if !(0.85...1.75).contains(metrics.aspectDeviation) {
            warnings.append(.unusualAspectRatio(width: content.width, height: content.height))
        }
        if content.images.count > layout.images.count {
            warnings.append(.imagesDropped(slots: layout.images.count, total: content.images.count))
        }

        // 1.–5. What is below the texts, or the one kept from a render that differs only in texts.
        let canvas: Canvas
        let key = backdropKey(background: background, screenshots: screenshots, bezels: bezels)
        if let key, let backdrop = cache?.picture(for: .backdrop(key)) {
            canvas = Canvas(backdrop)
        } else {
            canvas = Canvas(width: content.width, height: content.height)
            try drawBackdrop(background: background, screenshots: screenshots, bezels: bezels, on: canvas)
            if let key { cache?.storePicture(canvas.image, for: .backdrop(key)) }
        }

        // 6. Texts: lay out all of them first, then pick colors from the pixels behind
        //    them (before any text is drawn), then draw.
        let (header, footer, tags) = timed("text layout") {
            (layoutText(content.header, slot: layout.header, fonts: fonts),
             layoutText(content.footer, slot: layout.footer, fonts: fonts),
             layoutTags(fonts: fonts, laurel: laurel))
        }
        if header?.block.truncated == true { warnings.append(.textTruncated(field: "header")) }
        if let dropped = tags?.dropped { warnings.append(dropped) }
        if footer?.block.truncated == true { warnings.append(.textTruncated(field: "footer")) }
        warnings += fontWarnings(fonts: fonts, missing: [
            ("header", header?.block.missingCharacters ?? []),
            ("tags", tags?.missingCharacters ?? []),
            ("footer", footer?.block.missingCharacters ?? []),
        ])

        // Spans with their own color need no picked color; a text whose spans all have
        // one is drawn without picking (and without a contrast warning).
        var colors: [String: RGBColor] = [:]
        func color(for field: String, area: CGRect, needed: Bool) -> RGBColor {
            guard needed else { return fixedTextColor ?? bgColor.readableTextColor }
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
        let (headerColor, tagsColor, footerColor) = timed("text color picking") {
            (header.map { color(for: "header", area: $0.block.bounds(in: $0.box), needed: $0.block.usesSlotColor) },
             tags.flatMap { $0.items.isEmpty ? nil : color(for: "tags", area: $0.bounds, needed: $0.usesSlotColor) },
             footer.map { color(for: "footer", area: $0.block.bounds(in: $0.box), needed: $0.block.usesSlotColor) })
        }

        timed("text drawing") {
            if let header, let headerColor {
                header.block.draw(in: canvas, box: header.box, color: headerColor)
            }
            if let tags, let tagsColor {
                tags.draw(in: canvas, color: tagsColor, laurel: laurel)
            }
            if let footer, let footerColor {
                footer.block.draw(in: canvas, box: footer.box, color: footerColor)
            }
        }

        if rawPixels {
            return RenderResult(imageData: timed("copying pixels") { ImageCodec.straightPixels(canvas.image) }, format: format, warnings: warnings, textColors: colors)
        }
        let data: Data
        switch format {
        case .jpeg:
            data = try timed("jpeg encoding") { try ImageCodec.encodeJPEG(canvas.image, quality: jpegQuality) }
        case .png:
            // An opaque background makes every pixel opaque: no alpha channel (App Store
            // Connect rejects header images that have one).
            data = try timed("png encoding") {
                bgAlpha < 1 ? try ImageCodec.encodePNG(canvas.image) : try ImageCodec.encodeOpaquePNG(canvas.image)
            }
        }
        return RenderResult(imageData: data, format: format, warnings: warnings, textColors: colors)
    }

    /// The background and the devices: everything below the texts.
    private func drawBackdrop(
        background: RasterImage?, screenshots: [RasterImage?], bezels: [String: BezelGeometry], on canvas: Canvas
    ) throws {
        // 1. Background color, 2. gradient (below_image), 3. background image (blended by
        //    its opacity), 4. gradient (above_image)
        // An opaque gradient below the image covers the background color completely.
        let gradientHidesColor = GradientFill.opaqueShortcuts && gradient.map { $0.layer == .belowImage && $0.isOpaque } == true
        if !gradientHidesColor { timed("background color") { canvas.fill(bgColor, alpha: bgAlpha) } }
        if let gradient, gradient.layer == .belowImage { timed("gradient") { gradient.draw(on: canvas) } }
        if let background, content.bgImage.opacity > 0 {
            timed("background image") {
                canvas.draw(
                    background,
                    transform: .mapping(size: background.size, to: backgroundRect(for: background)),
                    opacity: content.bgImage.opacity
                )
            }
        }
        if let gradient, gradient.layer == .aboveImage { timed("gradient") { gradient.draw(on: canvas) } }
        // 5. Screenshots in list order (later ones on top), each after its shadow. With a
        //    bezel: screenshot clipped to the bezel's screen area, then the bezel over it,
        //    faded together by the opacity.
        for (index, screenshot) in screenshots.enumerated() {
            guard let screenshot, index < layout.images.count else { continue }
            let item = content.images[index]
            guard item.opacity > 0 else { continue }
            let bezel = bezelSources.indices.contains(index) ? bezelSources[index].flatMap { bezels[$0] } : nil
            try drawDevice(screenshot, bezel: bezel, slot: layout.images[index], item: item, on: canvas)
        }
    }

    /// Identifies what `drawBackdrop` draws; nil unless every image is a cached one.
    private func backdropKey(background: RasterImage?, screenshots: [RasterImage?], bezels: [String: BezelGeometry]) -> RenderCache.BackdropKey? {
        guard cache != nil else { return nil }
        var isComplete = true
        func id(_ image: RasterImage?) -> Int? {
            guard let image else { return nil }
            let id = image.validCacheTag?.id
            if id == nil { isComplete = false }
            return id
        }
        var content = content
        content.header = ""
        content.footer = ""
        content.tags = []
        content.laurel = LaurelImages()
        let key = RenderCache.BackdropKey(
            content: content, layoutSize: layout.canvas, slots: layout.images,
            images: ([background] + screenshots).map(id),
            bezels: bezelSources.map { source in id(source.flatMap { bezels[$0]?.image }) }
        )
        return isComplete ? key : nil
    }

    /// Static fonts can't follow the layout weights; characters no font has are reported per field.
    private func fontWarnings(fonts: FontProvider, missing: [(String, Set<Character>)]) -> [RenderWarning] {
        var warnings: [RenderWarning] = []
        var styles: [TextStyle] = []
        if !content.header.isBlank { styles += StyledText(content.header, weight: layout.header.font.weight, font: layout.header.font.name).usedStyles }
        for tag in tags { styles += StyledText(tag.text, weight: layout.tags.font.weight, font: layout.tags.font.name).usedStyles }
        if !content.footer.isBlank { styles += StyledText(content.footer, weight: layout.footer.font.weight, font: layout.footer.font.name).usedStyles }
        // The main font (nil) first, then the named fonts.
        for name in [nil] + fonts.named.keys.sorted() where fonts.faces[fonts.face(named: name)].weightAxis == nil {
            let used = styles.filter { $0.font == name }
            var seen = Set<Int>()
            let distinct = used.map(\.weight).filter { seen.insert($0.axisValue).inserted }
            // A single weight may simply be the static font's own weight. For a named font, a
            // weight asked for by a span is reported too.
            if let name {
                guard distinct.count > 1 || used.contains(where: \.setsWeight) else { continue }
                warnings.append(.namedFontWeightUnsupported(font: name, weights: distinct.map(\.rawValue)))
            } else if distinct.count > 1 {
                warnings.append(.fontWeightUnsupported(weights: distinct.map(\.rawValue)))
            }
        }
        for (field, characters) in missing where !characters.isEmpty {
            warnings.append(.missingGlyphs(field: field, characters: String(characters.sorted())))
        }
        return warnings
    }

    // MARK: - Images

    /// Draws one device (screenshot, with its frame if any) and its shadow.
    ///
    /// Without shadow and fading the device goes straight onto the canvas. Otherwise it is
    /// drawn on a layer as large as its (rotated) bounds first: the layer's alpha, blurred,
    /// is the shadow, and fading the layer as a whole keeps the screenshot from showing
    /// through the frame.
    func drawDevice(
        _ screenshot: RasterImage, bezel: BezelGeometry?, slot: MarketingLayout.ImageSlot, item: ScreenshotImage, on canvas: Canvas
    ) throws {
        let phone = bezel.map { phoneLayout(bezel: $0, screenshot: screenshot, slot: slot, item: item) }
        let plainRect = screenshotRect(for: screenshot, slot: slot, item: item)
        let device = phone?.bezel ?? plainRect
        // Rotate the whole device around its anchor point (on the bezel frame, or the screenshot).
        var rotation = Transform2D.identity
        if slot.rotation.degree % 360 != 0 {
            let pivot = CGPoint(
                x: device.minX + device.width * slot.rotation.anchor.horizontal,
                y: device.minY + device.height * slot.rotation.anchor.vertical
            )
            rotation = .rotation(degrees: Double(slot.rotation.degree), around: pivot)
        }

        func draw(on target: Canvas, _ placement: Transform2D) {
            let toTarget = rotation.then(placement)
            if let bezel, let phone {
                let frame = Transform2D.mapping(size: bezel.image.size, to: phone.bezel).then(toTarget)
                if let screen = bezel.perspective {
                    if let projection = Projection(from: screen.size, to: screen.corners) {
                        target.draw(
                            screenshot, in: phone.screenshot, projection: projection.then(frame), screen: screen.size,
                            mask: bezel.screenMask, maskBounds: bezel.screen, maskTransform: frame
                        )
                    }
                } else {
                    target.draw(screenshot, transform: .mapping(size: screenshot.size, to: phone.screenshot).then(toTarget), mask: (bezel.screenMask, frame))
                }
                target.draw(bezel.image, transform: frame)
            } else {
                let transform = Transform2D.mapping(size: screenshot.size, to: plainRect).then(toTarget)
                let radius = min(item.cornerRadius, plainRect.width / 2, plainRect.height / 2)
                if radius > 0, let mask = AlphaMask.roundedRect(width: plainRect.width, height: plainRect.height, radius: radius) {
                    let maskTransform = Transform2D.mapping(size: CGSize(width: mask.width, height: mask.height), to: plainRect).then(toTarget)
                    target.draw(screenshot, transform: transform, mask: (mask, maskTransform))
                } else {
                    target.draw(screenshot, transform: transform)
                }
            }
        }

        let shadow = slot.shadow
        let scale = metrics.uniformScale
        let hasShadow = shadow.opacity > 0
        if !hasShadow && item.opacity >= 1 {
            timed("screenshots and frames") { draw(on: canvas, .identity) }
            return
        }

        // Only the part of the device that can reach the canvas (itself or through its
        // shadow) needs a layer.
        let sigma = shadow.blur * scale / 2
        let offsetX = (shadow.offsetX * scale).rounded(), offsetY = (shadow.offsetY * scale).rounded()
        let reach = hasShadow ? (3 * sigma).rounded(.up) + 1 : 0
        let visible = canvas.bounds.insetBy(dx: -(reach + abs(offsetX)), dy: -(reach + abs(offsetY)))
        let area = rotation.boundingBox(of: device).insetBy(dx: -1, dy: -1).intersection(visible).integral
        guard !area.isNull, area.width >= 1, area.height >= 1 else { return }
        let pixels = Int(area.width).multipliedReportingOverflow(by: Int(area.height))
        guard !pixels.overflow, pixels.partialValue <= RenderLimits.maxLayerPixels else {
            throw MarketingRenderError.renderFailed("an image slot is too large to draw (\(Int(area.width))x\(Int(area.height)) pixels)")
        }
        // The device's own pixels depend only on the images and where they are: a render that
        // changes anything else (e.g. the background, or another device) reuses them.
        let padding = Int(reach)
        let key = cache.flatMap { _ in
            shadowKey(screenshot: screenshot, bezel: bezel, phone: phone, plainRect: plainRect, rotation: rotation,
                      cornerRadius: item.cornerRadius, area: area, padding: padding, sigma: sigma)
        }
        let layer: Canvas
        if let key, let device = cache?.picture(for: .device(key)) {
            layer = Canvas(device)
        } else {
            layer = Canvas(width: Int(area.width), height: Int(area.height))
            timed("screenshots and frames") { draw(on: layer, .translation(-area.minX, -area.minY)) }
            if let key { cache?.storePicture(layer.image, for: .device(key)) }
        }

        if hasShadow {
            // So does its blurred alpha.
            let blurred: (width: Int, height: Int, values: [Float])
            if let key, let cached = cache?.shadow(for: key) {
                blurred = cached
            } else {
                var coverage = timed("shadow coverage") { layer.alphaCoverage(padding: padding) }
                timed("shadow blur") { ShadowBlur.gaussian(&coverage.values, width: coverage.width, height: coverage.height, sigma: sigma) }
                blurred = (coverage.width, coverage.height, coverage.values)
                if let key { cache?.storeShadow(blurred, for: key) }
            }
            let coverage = Coverage(
                originX: Int(area.minX) - padding + Int(offsetX), originY: Int(area.minY) - padding + Int(offsetY),
                width: blurred.width, height: blurred.height, values: blurred.values
            )
            let shadowColor = try RGBColor(hex: shadow.color)
            timed("shadow fill") { canvas.fill(coverage, color: shadowColor, opacity: shadow.opacity * item.opacity) }
        }
        timed("layer compositing") { canvas.composite(layer.image, x: Int(area.minX), y: Int(area.minY), opacity: item.opacity) }
    }

    /// Identifies a blurred shadow: the images drawn (by their cache tags, so only cached
    /// images qualify), where and how they were drawn, and the blur. nil without tags.
    private func shadowKey(
        screenshot: RasterImage, bezel: BezelGeometry?, phone: (bezel: CGRect, screen: CGRect, screenshot: CGRect)?,
        plainRect: CGRect, rotation: Transform2D, cornerRadius: Double, area: CGRect, padding: Int, sigma: Double
    ) -> RenderCache.ShadowKey? {
        guard let screenshotID = screenshot.validCacheTag?.id else { return nil }
        var bezelID: Int?
        if let bezel {
            guard let id = bezel.image.validCacheTag?.id else { return nil }
            bezelID = id
        }
        var geometry: [Double] = []
        for rect in [plainRect, area] + (phone.map { [$0.bezel, $0.screen, $0.screenshot] } ?? []) {
            geometry += [rect.minX, rect.minY, rect.width, rect.height]
        }
        geometry += [rotation.a, rotation.b, rotation.c, rotation.d, rotation.tx, rotation.ty, cornerRadius, Double(padding), sigma]
        return RenderCache.ShadowKey(screenshot: screenshotID, bezel: bezelID, geometry: geometry)
    }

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
    /// screenshot keeps its aspect ratio and is scaled just enough to cover the whole screen
    /// area, its `screen_anchor` point on the same point of the screen area; whatever falls
    /// outside it is clipped by the mask.
    ///
    /// For a frame seen at an angle the screenshot covers the flat screen instead: its rect is
    /// then on the flat screen (`BezelScreen.size`), not on the canvas.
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
        let covered = bezel.perspective.map { CGRect(origin: .zero, size: $0.size) } ?? screen
        let cover = max(covered.width / Double(screenshot.width), covered.height / Double(screenshot.height))
        let size = CGSize(width: Double(screenshot.width) * cover, height: Double(screenshot.height) * cover)
        let anchor = item.screenAnchor
        let screenshotRect = CGRect(
            x: covered.minX + (covered.width - size.width) * anchor.horizontal,
            y: covered.minY + (covered.height - size.height) * anchor.vertical,
            width: size.width, height: size.height
        )
        return (frame, screen, screenshotRect)
    }

    // MARK: - Text layout

    private func layoutText(_ text: RichText, slot: MarketingLayout.TextSlot, fonts: FontProvider) -> (block: TextBlock, box: CGRect)? {
        let box = metrics.rect(slot.frame)
        guard let block = TextLayout.fit(
            StyledText(text, weight: slot.font.weight, font: slot.font.name),
            in: box,
            maxSize: slot.font.maxSize * metrics.uniformScale,
            minSize: slot.font.minSize * metrics.uniformScale,
            lineHeight: slot.lineHeight,
            maxLines: slot.maxLines,
            weight: slot.font.weight,
            fonts: fonts,
            rightToLeft: rightToLeft,
            alignment: slot.alignment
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
                text: StyledText(tag.text, weight: slot.font.weight, font: slot.font.name), style: tag.style, maxLines: tag.maxLines, maxHeight: box.height,
                fontSize: slot.font.size * metrics.uniformScale, weight: slot.font.weight,
                fonts: fonts, laurel: laurel, rightToLeft: rightToLeft
            )
        }
        return TagRow.layout(badges, in: box, minGap: slot.minGap * metrics.uniformScale, distribution: slot.distribution, rightToLeft: rightToLeft)
    }
}
