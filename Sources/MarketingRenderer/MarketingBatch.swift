#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

// MARK: - JSON values

/// Any JSON value, for merging partial content and render settings before decoding them.
public indirect enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    /// `override` on top of this value: objects merge key by key (recursively); anything
    /// else, arrays included, is replaced by `override`.
    func merged(with override: JSONValue?) -> JSONValue {
        guard let override else { return self }
        guard case .object(var base) = self, case .object(let top) = override else { return override }
        for (key, value) in top {
            base[key] = base[key].map { $0.merged(with: value) } ?? value
        }
        return .object(base)
    }

    /// Every string with `placeholder` replaced by `value`.
    func replacing(_ placeholder: String, with value: String) -> JSONValue {
        switch self {
        case .string(let string): return .string(string.replacing(placeholder, with: value))
        case .array(let items): return .array(items.map { $0.replacing(placeholder, with: value) })
        case .object(let object): return .object(object.mapValues { $0.replacing(placeholder, with: value) })
        default: return self
        }
    }

    /// Keys of an object; empty for other values.
    var keys: [String] {
        if case .object(let object) = self { return Array(object.keys) }
        return []
    }

    func decoded<T: Decodable>(as type: T.Type) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONEncoder().encode(self))
    }
}

// MARK: - Manifest

/// Many marketing images in one run: slides × locales × targets (sizes), written as
/// `<output>/<target path>/<slide name>.jpg` (`.png` with `render.format` "png"). With target paths such as
/// `apple/{locale}/iphone-67`, the output is the tree `apple assets upload` and
/// `google assets upload` read.
///
/// Every string may contain `{locale}`, replaced by the locale being rendered. Relative
/// paths (layouts, fonts, images, output) are resolved against the manifest's folder.
///
/// Content per image is merged (objects merge, everything else replaces): `content` ←
/// locale ← slide ← slide locale ← target ← slide target ← slide target locale ← the
/// target's size. Render settings merge the same way. A slide's layout for a target is `slides[].targets.<name>.layout`,
/// else the target's `layout`, else the slide's.
public struct MarketingBatchManifest: Decodable, Equatable, Sendable {
    /// 2 added `targets[].slides` and `slides[].targets.<name>.locales`. They need version 2, so that an
    /// appitool that doesn't know them refuses the manifest instead of rendering every slide.
    public static let currentVersion = 2
    public static let supportedVersions = 1...currentVersion
    public static let localePlaceholder = "{locale}"

    public var version: Int
    /// Output folder; empty means the manifest's folder.
    public var output: String
    /// Render settings for every image: `font`, `fallback_fonts`, `text_color`, `quality`, `format`, `rtl`.
    public var render: JSONValue?
    /// Content keys shared by every image (partial content).
    public var content: JSONValue?
    /// Locales to render, each with optional `render` and `content` on top of the shared ones.
    public var locales: [String: Entry]
    public var targets: [Target]
    public var slides: [Slide]

    public struct Entry: Decodable, Equatable, Sendable {
        public var render: JSONValue?
        public var content: JSONValue?
    }

    /// One output size, written under `path`. A named target can change the layout, render
    /// settings and content of every slide (e.g. a tablet layout, frame and screenshots), and
    /// slides can override those per target in `slides[].targets.<name>`.
    public struct Target: Decodable, Equatable, Sendable {
        public var path: String
        public var width: Int
        public var height: Int
        /// Name used by `slides[].targets`; empty means the target has no name.
        public var name: String
        /// Layout for every slide of this target; empty keeps each slide's layout.
        public var layout: String
        /// Names of the slides of this target, in store order: files are numbered by their
        /// position (`01-<slide name>`). `nil` renders every slide as `<slide name>`, empty none.
        /// Needs version 2.
        public var slides: [String]?
        public var render: JSONValue?
        public var content: JSONValue?

        enum CodingKeys: String, CodingKey { case path, width, height, name, layout, slides, render, content }

        public init(
            path: String, width: Int, height: Int, name: String = "", layout: String = "", slides: [String]? = nil,
            render: JSONValue? = nil, content: JSONValue? = nil
        ) {
            self.path = path
            self.width = width
            self.height = height
            self.name = name
            self.layout = layout
            self.slides = slides
            self.render = render
            self.content = content
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            path = try container.decode(String.self, forKey: .path)
            width = try container.decode(Int.self, forKey: .width)
            height = try container.decode(Int.self, forKey: .height)
            name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
            layout = try container.decodeIfPresent(String.self, forKey: .layout) ?? ""
            slides = try container.decodeIfPresent([String].self, forKey: .slides)
            render = try container.decodeIfPresent(JSONValue.self, forKey: .render)
            content = try container.decodeIfPresent(JSONValue.self, forKey: .content)
        }
    }

    /// A slide's settings for one named target.
    public struct TargetEntry: Decodable, Equatable, Sendable {
        /// Layout of this slide for the target; empty keeps the target's (or the slide's) layout.
        public var layout: String
        public var render: JSONValue?
        public var content: JSONValue?
        /// Per-locale `render` and `content` for this slide and target (e.g. a shorter headline).
        /// Needs version 2.
        public var locales: [String: Entry]

        enum CodingKeys: String, CodingKey { case layout, render, content, locales }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            layout = try container.decodeIfPresent(String.self, forKey: .layout) ?? ""
            render = try container.decodeIfPresent(JSONValue.self, forKey: .render)
            content = try container.decodeIfPresent(JSONValue.self, forKey: .content)
            locales = try container.decodeIfPresent([String: Entry].self, forKey: .locales) ?? [:]
        }
    }

    public struct Slide: Decodable, Equatable, Sendable {
        /// Output file name without extension, e.g. `01-hero` (sorts the store order). Targets
        /// with `slides` add the number themselves, so names need none there.
        public var name: String
        /// Layout JSON: file path (relative to the manifest), `file://` or http(s) URL.
        public var layout: String
        public var render: JSONValue?
        public var content: JSONValue?
        /// Per-locale `render` and `content` for this slide (e.g. its texts).
        public var locales: [String: Entry]
        /// Per-target `layout`, `render`, `content` and `locales`, by target name.
        public var targets: [String: TargetEntry]

        enum CodingKeys: String, CodingKey { case name, layout, render, content, locales, targets }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            layout = try container.decode(String.self, forKey: .layout)
            render = try container.decodeIfPresent(JSONValue.self, forKey: .render)
            content = try container.decodeIfPresent(JSONValue.self, forKey: .content)
            locales = try container.decodeIfPresent([String: Entry].self, forKey: .locales) ?? [:]
            targets = try container.decodeIfPresent([String: TargetEntry].self, forKey: .targets) ?? [:]
        }
    }

    enum CodingKeys: String, CodingKey { case version, output, render, content, locales, targets, slides }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        output = try container.decodeIfPresent(String.self, forKey: .output) ?? ""
        render = try container.decodeIfPresent(JSONValue.self, forKey: .render)
        content = try container.decodeIfPresent(JSONValue.self, forKey: .content)
        locales = try container.decode([String: Entry].self, forKey: .locales)
        targets = try container.decode([Target].self, forKey: .targets)
        slides = try container.decode([Slide].self, forKey: .slides)
    }

    public static func decode(from data: Data) throws -> MarketingBatchManifest {
        do {
            return try JSONDecoder().decode(MarketingBatchManifest.self, from: data)
        } catch let error as DecodingError {
            throw MarketingRenderError.invalidManifest(readableMessage(for: error))
        }
    }

    /// A small manifest showing every key, as a starting point.
    public static let template = #"""
    {
      "version": 2,
      "output": "store",
      "render": { "font": "fonts/Inter.ttf", "fallback_fonts": [], "text_color": "", "quality": 0.9, "format": "jpeg", "rtl": false },
      "content": { "bg_color": "#0C0A09", "bezel": { "path": "bezel.png" } },
      "locales": {
        "en-US": {},
        "ar": { "render": { "rtl": true, "fallback_fonts": ["fonts/NotoSansArabic.ttf"] } }
      },
      "targets": [
        { "name": "iphone", "path": "apple/{locale}/iphone-67", "width": 1320, "height": 2868, "slides": ["hero", "clues"] },
        {
          "name": "ipad", "path": "apple/{locale}/ipad-pro-129", "width": 2048, "height": 2732,
          "layout": "layouts/tablet.json", "slides": ["clues", "hero"], "render": {}, "content": { "bezel": { "path": "ipad-bezel.png" } }
        },
        { "name": "android", "path": "google/{locale}/phone", "width": 1080, "height": 1920, "slides": ["hero"] }
      ],
      "slides": [
        {
          "name": "hero",
          "layout": "layouts/large-header.json",
          "content": { "images": [{ "path": "screenshots/{locale}/home.png" }] },
          "locales": {
            "en-US": { "content": { "header": "Crack the case before midnight" } },
            "ar": { "content": { "header": "حل القضية قبل منتصف الليل" } }
          },
          "targets": {
            "ipad": {
              "layout": "", "render": {}, "content": { "images": [{ "path": "screenshots/{locale}/ipad-home.png" }] },
              "locales": { "en-US": { "content": { "header": "Crack the case on the big screen" } } }
            },
            "android": { "layout": "layouts/android.json" }
          }
        },
        {
          "name": "clues",
          "layout": "layouts/large-header.json",
          "content": { "images": [{ "path": "screenshots/{locale}/clues.png" }] },
          "locales": {
            "en-US": { "content": { "header": "Every clue counts" } },
            "ar": { "content": { "header": "كل دليل مهم" } }
          }
        }
      ]
    }

    """#
}

/// Render settings of a batch, after merging (`render` objects).
struct BatchRenderSettings: Decodable {
    static let keys: Set<String> = ["font", "fallback_fonts", "fonts", "text_color", "quality", "format", "rtl"]

    var font: String?
    var fallbackFonts: [String]?
    var fonts: [String: String]?
    var textColor: String?
    var quality: Double?
    var format: String?
    var rtl: Bool?

    enum CodingKeys: String, CodingKey {
        case font, fonts, quality, format, rtl
        case fallbackFonts = "fallback_fonts"
        case textColor = "text_color"
    }
}

// MARK: - Planning and rendering

/// One image of a batch, fully resolved and validated.
public struct MarketingBatchJob: Sendable {
    public let slide: String
    public let locale: String
    /// The target's path with the locale filled in.
    public let target: String
    public let outputURL: URL
    public let layout: MarketingLayout
    public let content: MarketingContent
    public let options: RenderOptions
}

public enum MarketingBatch {
    /// Reads a manifest file and plans every image: layouts are loaded and every content is
    /// merged, decoded and validated, so any error is reported before a file is written.
    ///
    /// - Parameters:
    ///   - manifest: Path to the manifest JSON.
    ///   - output: Output folder overriding the manifest's `output` (relative to the current folder).
    ///   - locales: Only these locales (empty: all). Unknown names are an error.
    ///   - slides: Only these slides (empty: all). Unknown names are an error.
    ///   - targets: Only the targets with these names (empty: all). Unknown names are an error.
    ///   - warn: Called for each chosen target whose `slides` list is empty.
    public static func plan(
        manifest: String, output: String? = nil, locales: [String] = [], slides: [String] = [], targets: [String] = [],
        warn: (String) -> Void = { _ in }
    ) async throws -> [MarketingBatchJob] {
        let manifestURL = URL(fileURLWithPath: expandingTilde(manifest))
        guard let data = FileManager.default.contents(atPath: manifestURL.path) else {
            throw MarketingRenderError.manifestNotFound(manifestURL.path)
        }
        let decoded = try MarketingBatchManifest.decode(from: data)
        let base = manifestURL.deletingLastPathComponent()
        let outputRoot: URL
        if let output, !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            outputRoot = URL(fileURLWithPath: expandingTilde(output))
        } else {
            outputRoot = resolve(decoded.output, against: base)
        }
        return try await plan(decoded, baseDirectory: base, outputRoot: outputRoot, locales: locales, slides: slides, targets: targets, warn: warn)
    }

    /// Plans a decoded manifest. Relative paths resolve against `baseDirectory`.
    public static func plan(
        _ manifest: MarketingBatchManifest, baseDirectory: URL, outputRoot: URL, locales localeFilter: [String] = [], slides slideFilter: [String] = [],
        targets targetFilter: [String] = [], warn: (String) -> Void = { _ in }
    ) async throws -> [MarketingBatchJob] {
        func fail(_ message: String) -> MarketingRenderError { .invalidManifest(message) }

        let versions = MarketingBatchManifest.supportedVersions
        guard versions.contains(manifest.version) else {
            throw fail("unsupported version \(manifest.version), expected \(versions.lowerBound) to \(versions.upperBound)")
        }
        if manifest.version < 2 {
            if let target = manifest.targets.first(where: { $0.slides != nil }) {
                throw fail("target \(target.path): slides needs \"version\": 2")
            }
            if let slide = manifest.slides.first(where: { $0.targets.values.contains { !$0.locales.isEmpty } }) {
                throw fail("slide \"\(slide.name)\": targets.<name>.locales needs \"version\": 2")
            }
        }
        guard !manifest.locales.isEmpty else { throw fail("locales must name at least one locale") }
        guard !manifest.targets.isEmpty else { throw fail("targets must have at least one target") }
        guard !manifest.slides.isEmpty else { throw fail("slides must have at least one slide") }
        var targetNames = Set<String>()
        for (index, target) in manifest.targets.enumerated() {
            guard !target.path.trimmingCharacters(in: .whitespaces).isEmpty else { throw fail("targets[\(index)].path must not be empty") }
            let targetName = target.name.trimmingCharacters(in: .whitespaces)
            if !targetName.isEmpty, !targetNames.insert(targetName).inserted {
                throw fail("target name \"\(targetName)\" is used twice")
            }
        }
        var names = Set<String>()
        for (index, slide) in manifest.slides.enumerated() {
            let name = slide.name.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !name.contains("/"), !name.contains("\\"), name != ".", name != ".." else {
                throw fail("slides[\(index)].name must be a file name (no slashes), got \"\(slide.name)\"")
            }
            guard names.insert(name).inserted else { throw fail("slide name \"\(name)\" is used twice") }
            guard !slide.layout.trimmingCharacters(in: .whitespaces).isEmpty else { throw fail("slides[\(index)].layout must not be empty") }
            for locale in slide.locales.keys where manifest.locales[locale] == nil {
                throw fail("slide \"\(name)\" has texts for \"\(locale)\", which is not in locales")
            }
            for target in slide.targets.keys.sorted() where !targetNames.contains(target) {
                throw fail("slide \"\(name)\" has settings for target \"\(target)\", but no target has that name")
            }
            for (target, entry) in slide.targets.sorted(by: { $0.key < $1.key }) {
                for locale in entry.locales.keys.sorted() where manifest.locales[locale] == nil {
                    throw fail("slide \"\(name)\" has texts for \"\(locale)\" in targets.\(target), which is not in locales")
                }
            }
        }
        // Per target: slide name → file name without extension. Targets with `slides` number
        // their files from the full list, so filters never rename a file.
        let fileNames: [[String: String]] = try manifest.targets.map { target in
            guard let list = target.slides else { return Dictionary(uniqueKeysWithValues: names.map { ($0, $0) }) }
            var result: [String: String] = [:]
            for (index, listed) in list.enumerated() {
                let name = listed.trimmingCharacters(in: .whitespaces)
                guard names.contains(name) else { throw fail("target \(target.path): slides names \"\(name)\", which is not in the manifest's slides") }
                guard result[name] == nil else { throw fail("target \(target.path): slides names \"\(name)\" twice") }
                result[name] = (index < 9 ? "0" : "") + "\(index + 1)-\(name)"
            }
            return result
        }
        for locale in localeFilter where manifest.locales[locale] == nil {
            throw fail("--locale \(locale) is not in the manifest's locales (\(manifest.locales.keys.sorted().joined(separator: ", ")))")
        }
        for slide in slideFilter where !names.contains(slide) {
            throw fail("slide \"\(slide)\" is not in the manifest (\(manifest.slides.map(\.name).joined(separator: ", ")))")
        }
        for target in targetFilter where !targetNames.contains(target) {
            let known = targetNames.isEmpty ? "no target has a name" : targetNames.sorted().joined(separator: ", ")
            throw fail("target \"\(target)\" is not in the manifest (\(known))")
        }
        try checkRenderKeys(manifest.render, "render")
        for (locale, entry) in manifest.locales { try checkRenderKeys(entry.render, "locales.\(locale).render") }
        for (index, target) in manifest.targets.enumerated() { try checkRenderKeys(target.render, "targets[\(index)].render") }
        for slide in manifest.slides {
            try checkRenderKeys(slide.render, "slide \"\(slide.name)\" render")
            for (locale, entry) in slide.locales { try checkRenderKeys(entry.render, "slide \"\(slide.name)\" locales.\(locale).render") }
            for (target, entry) in slide.targets {
                try checkRenderKeys(entry.render, "slide \"\(slide.name)\" targets.\(target).render")
                for (locale, own) in entry.locales {
                    try checkRenderKeys(own.render, "slide \"\(slide.name)\" targets.\(target).locales.\(locale).render")
                }
            }
        }

        let locales = manifest.locales.keys.sorted().filter { localeFilter.isEmpty || localeFilter.contains($0) }
        let slides = manifest.slides.filter { slideFilter.isEmpty || slideFilter.contains($0.name.trimmingCharacters(in: .whitespaces)) }
        let targets = zip(manifest.targets, fileNames).filter { target, _ in
            targetFilter.isEmpty || targetFilter.contains(target.name.trimmingCharacters(in: .whitespaces))
        }

        for (target, files) in targets where files.isEmpty {
            let targetName = target.name.trimmingCharacters(in: .whitespaces)
            warn("target \(targetName.isEmpty ? target.path : "\"\(targetName)\"") has an empty slides list; nothing is rendered for it")
        }

        // The layout of a slide for a target: the slide's own for that target, else the
        // target's, else the slide's. Each layout is loaded once.
        func layoutSource(_ slide: MarketingBatchManifest.Slide, _ target: MarketingBatchManifest.Target) -> String {
            let name = target.name.trimmingCharacters(in: .whitespaces)
            if !name.isEmpty, let own = slide.targets[name]?.layout, !own.trimmingCharacters(in: .whitespaces).isEmpty { return own }
            if !target.layout.trimmingCharacters(in: .whitespaces).isEmpty { return target.layout }
            return slide.layout
        }
        var layouts: [String: MarketingLayout] = [:]
        for slide in slides {
            for (target, files) in targets where files[slide.name.trimmingCharacters(in: .whitespaces)] != nil {
                let source = layoutSource(slide, target)
                guard layouts[source] == nil else { continue }
                do {
                    layouts[source] = try await MarketingLayout.load(from: source, baseDirectory: baseDirectory)
                } catch let error as MarketingRenderError {
                    throw fail("slide \"\(slide.name)\", target \(target.path): \(error.description)")
                }
            }
        }

        let placeholder = MarketingBatchManifest.localePlaceholder
        var jobs: [MarketingBatchJob] = []
        var outputs = Set<String>()
        for slide in slides {
            let name = slide.name.trimmingCharacters(in: .whitespaces)
            for locale in locales {
                let localeEntry = manifest.locales[locale]
                let slideEntry = slide.locales[locale]
                let sharedRender = JSONValue.object([:])
                    .merged(with: manifest.render).merged(with: localeEntry?.render)
                    .merged(with: slide.render).merged(with: slideEntry?.render)
                let sharedContent = JSONValue.object([:])
                    .merged(with: manifest.content).merged(with: localeEntry?.content)
                    .merged(with: slide.content).merged(with: slideEntry?.content)
                for (target, files) in targets {
                    guard let fileName = files[name] else { continue }
                    let layout = layouts[layoutSource(slide, target)]!
                    let targetName = target.name.trimmingCharacters(in: .whitespaces)
                    let slideTarget = targetName.isEmpty ? nil : slide.targets[targetName]
                    let slideTargetLocale = slideTarget?.locales[locale]
                    let targetPath = target.path.replacing(placeholder, with: locale)
                    let where_ = "slide \"\(name)\", locale \(locale), target \(targetPath)"
                    let render = sharedRender.merged(with: target.render).merged(with: slideTarget?.render).merged(with: slideTargetLocale?.render)
                        .replacing(placeholder, with: locale)
                    let merged = sharedContent
                        .merged(with: target.content).merged(with: slideTarget?.content).merged(with: slideTargetLocale?.content)
                        .merged(with: .object(["width": .number(Double(target.width)), "height": .number(Double(target.height))]))
                        .replacing(placeholder, with: locale)
                    let content: MarketingContent
                    let settings: BatchRenderSettings
                    do {
                        content = try MarketingContent.decode(from: JSONEncoder().encode(merged))
                        settings = try render.decoded(as: BatchRenderSettings.self)
                    } catch let error as MarketingRenderError {
                        throw fail("\(where_): \(error.description)")
                    } catch let error as DecodingError {
                        throw fail("\(where_): render: \(readableMessage(for: error))")
                    }
                    let quality = settings.quality ?? 0.9
                    guard (0...1).contains(quality) else { throw fail("\(where_): render.quality must be between 0 and 1, got \(quality)") }
                    let formatName = settings.format?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
                    guard let format = formatName.isEmpty ? .jpeg : MarketingImageFormat(rawValue: formatName) else {
                        let names = MarketingImageFormat.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: " or ")
                        throw fail("\(where_): render.format must be \(names), got \"\(settings.format ?? "")\"")
                    }
                    let options = RenderOptions(
                        font: settings.font.map { fontPath($0, base: baseDirectory) },
                        fallbackFonts: (settings.fallbackFonts ?? []).map { fontPath($0, base: baseDirectory) },
                        fonts: (settings.fonts ?? [:]).mapValues { fontPath($0, base: baseDirectory) },
                        textColor: settings.textColor,
                        jpegQuality: quality,
                        format: format,
                        baseDirectory: baseDirectory,
                        rightToLeft: settings.rtl ?? false
                    )
                    do {
                        _ = try PreparedRender(layout: layout, content: content, options: options)
                    } catch let error as MarketingRenderError {
                        throw fail("\(where_): \(error.description)")
                    }
                    let outputURL = outputRoot.appendingPathComponent(targetPath).appendingPathComponent("\(fileName).\(format.fileExtension)").standardizedFileURL
                    guard outputs.insert(outputURL.path).inserted else {
                        throw fail("\(where_): writes \(outputURL.path) again (give each target its own path, with {locale} if there are several locales)")
                    }
                    jobs.append(MarketingBatchJob(
                        slide: name, locale: locale, target: targetPath, outputURL: outputURL, layout: layout, content: content, options: options
                    ))
                }
            }
        }
        guard !jobs.isEmpty else { throw fail("nothing to render: none of the chosen targets uses the chosen slides") }
        return jobs
    }

    /// Renders and writes every job, several at a time. Fonts are loaded once per distinct
    /// font set. `progress` is called (one at a time) after each file is written.
    public static func render(
        _ jobs: [MarketingBatchJob], concurrency: Int = defaultConcurrency,
        progress: (MarketingBatchJob, [RenderWarning]) -> Void = { _, _ in }
    ) async throws {
        struct FontKey: Hashable { var font: String?; var fallbacks: [String]; var named: [String: String] }
        var fonts: [FontKey: FontProvider] = [:]
        for job in jobs {
            let key = FontKey(font: job.options.font, fallbacks: job.options.fallbackFonts, named: job.options.fonts)
            if fonts[key] == nil {
                fonts[key] = try await FontProvider.load(job.options.font, fallbacks: job.options.fallbackFonts, named: job.options.fonts, baseDirectory: job.options.baseDirectory)
            }
        }
        let fontSets = fonts

        try await withThrowingTaskGroup(of: (Int, [RenderWarning]).self) { group in
            var next = 0
            func start() {
                guard next < jobs.count else { return }
                let index = next, job = jobs[index]
                let provider = fontSets[FontKey(font: job.options.font, fallbacks: job.options.fallbackFonts, named: job.options.fonts)]
                next += 1
                group.addTask {
                    let result = try await renderMarketingImage(layout: job.layout, content: job.content, options: job.options, fonts: provider)
                    do {
                        try FileManager.default.createDirectory(at: job.outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try result.imageData.write(to: job.outputURL)
                    } catch {
                        throw MarketingRenderError.outputWriteFailed(path: job.outputURL.path, reason: error.localizedDescription)
                    }
                    return (index, result.warnings)
                }
            }
            for _ in 0..<max(1, concurrency) { start() }
            for try await (index, warnings) in group {
                progress(jobs[index], warnings)
                start()
            }
        }
    }

    /// One render per CPU core (each render works on one core).
    public static var defaultConcurrency: Int {
        #if os(WASI)
        return 1
        #else
        return max(1, ProcessInfo.processInfo.activeProcessorCount)
        #endif
    }

    // MARK: Helpers

    private static func checkRenderKeys(_ value: JSONValue?, _ name: String) throws {
        guard let value else { return }
        guard case .object = value else { throw MarketingRenderError.invalidManifest("\(name) must be an object") }
        let unknown = value.keys.filter { !BatchRenderSettings.keys.contains($0) }.sorted()
        if !unknown.isEmpty {
            throw MarketingRenderError.invalidManifest(
                "\(name) has unknown keys \(unknown.joined(separator: ", ")); use \(BatchRenderSettings.keys.sorted().joined(separator: ", "))"
            )
        }
    }

    /// `path` against `base` (absolute and `~` paths stay as they are); empty is `base`.
    static func resolve(_ path: String, against base: URL) -> URL {
        let trimmed = expandingTilde(path.trimmingCharacters(in: .whitespacesAndNewlines))
        if trimmed.isEmpty { return base }
        return trimmed.hasPrefix("/") ? URL(fileURLWithPath: trimmed) : base.appendingPathComponent(trimmed)
    }

    /// Font paths in a manifest are relative to the manifest; URLs, `data:` URLs and base64 pass through.
    static func fontPath(_ value: String, base: URL) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.contains("://") || trimmed.lowercased().hasPrefix("data:") { return trimmed }
        let url = resolve(trimmed, against: base)
        return FileManager.default.fileExists(atPath: url.path) ? url.standardizedFileURL.path : trimmed
    }
}
