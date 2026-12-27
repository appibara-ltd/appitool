import CHarfBuzz
#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(WASILibc)
import WASILibc
#endif

/// OpenType tag as HarfBuzz uses it (the C `HB_TAG` macro).
func fontTag(_ string: StaticString) -> UInt32 {
    let bytes = string.utf8Start
    return UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])
}

/// One font file: TrueType or OpenType, static or variable.
///
/// Sendable: every property is immutable after `init`, and a HarfBuzz face is safe to read
/// from several threads once created.
final class FontFace: @unchecked Sendable {
    let source: String
    let face: OpaquePointer
    let unitsPerEm: Double
    /// Range of the `wght` axis for variable fonts; nil for static fonts.
    let weightAxis: ClosedRange<Double>?
    /// Range of the `opsz` (optical size) axis, if the font has one.
    let opticalSizeAxis: ClosedRange<Double>?
    /// Whether the font has color glyphs we can draw: COLR (v0 layers or v1 paint) or
    /// PNG bitmaps (CBDT, sbix). SVG-only color fonts don't count.
    let hasColorGlyphs: Bool

    convenience init(data: Data, source: String) throws {
        // UInt32(exactly:) instead of Int(UInt32.max), which traps where Int is 32-bit (wasm32).
        guard !data.isEmpty, UInt32(exactly: data.count) != nil else { throw MarketingRenderError.invalidFont(source) }
        let blob = data.withUnsafeBytes { bytes in
            hb_blob_create(
                bytes.baseAddress?.assumingMemoryBound(to: CChar.self), UInt32(bytes.count),
                HB_MEMORY_MODE_DUPLICATE, nil, nil
            )
        }
        defer { hb_blob_destroy(blob) }
        try self.init(blob: blob, source: source)
    }

    /// Maps a font file into memory instead of reading it (Apple Color Emoji is ~190 MB).
    /// The mapping is never released, so use it only for faces kept for the whole process.
    convenience init(mappingFile path: String) throws {
        #if os(WASI)
        // WASI has no mmap: read the file instead (there are no system fonts to map there anyway).
        guard let data = FileManager.default.contents(atPath: path), !data.isEmpty else {
            throw MarketingRenderError.fontNotFound(path)
        }
        try self.init(data: data, source: path)
        #else
        let descriptor = open(path, O_RDONLY)
        guard descriptor >= 0 else { throw MarketingRenderError.fontNotFound(path) }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_size > 0, info.st_size <= off_t(UInt32.max) else {
            throw MarketingRenderError.invalidFont(path)
        }
        let size = Int(info.st_size)
        guard let address = mmap(nil, size, PROT_READ, MAP_PRIVATE, descriptor, 0),
              address != UnsafeMutableRawPointer(bitPattern: -1)
        else { throw MarketingRenderError.invalidFont(path) }
        let blob = hb_blob_create(address.assumingMemoryBound(to: CChar.self), UInt32(size), HB_MEMORY_MODE_READONLY, nil, nil)
        defer { hb_blob_destroy(blob) }
        do {
            try self.init(blob: blob, source: path)
        } catch {
            munmap(address, size)
            throw error
        }
        #endif
    }

    private init(blob: OpaquePointer?, source: String) throws {
        self.source = source
        guard let face = hb_face_create(blob, 0), hb_face_get_glyph_count(face) > 0 else {
            throw MarketingRenderError.invalidFont(source)
        }
        self.face = face
        unitsPerEm = Double(max(1, hb_face_get_upem(face)))

        var count = hb_ot_var_get_axis_count(face)
        var axes = [hb_ot_var_axis_info_t](repeating: hb_ot_var_axis_info_t(), count: Int(count))
        if count > 0 { _ = hb_ot_var_get_axis_infos(face, 0, &count, &axes) }
        func range(_ tag: UInt32) -> ClosedRange<Double>? {
            axes.prefix(Int(count)).first { $0.tag == tag }.map { Double($0.min_value)...Double($0.max_value) }
        }
        weightAxis = range(fontTag("wght"))
        opticalSizeAxis = range(fontTag("opsz"))
        hasColorGlyphs = hb_ot_color_has_paint(face) != 0 || hb_ot_color_has_layers(face) != 0 || hb_ot_color_has_png(face) != 0
    }

    deinit { hb_face_destroy(face) }
}

/// A face at one weight and optical size, at units-per-em scale.
///
/// Sendable: the HarfBuzz font is configured only in `init` (HarfBuzz fonts are safe to
/// share once no longer modified), and the glyph caches are guarded by `lock`.
final class FontInstance: @unchecked Sendable {
    let face: FontFace
    let font: OpaquePointer
    private var outlines: [UInt32: [OutlineCommand]] = [:]
    private var colorGlyphs: [UInt32: Bool] = [:]
    private let lock = NSLock()

    enum OutlineCommand {
        case move(Float, Float)
        case line(Float, Float)
        case quad(Float, Float, Float, Float)
        case cubic(Float, Float, Float, Float, Float, Float)
        case close
    }

    init(face: FontFace, weight: Double, opticalSize: Double) {
        self.face = face
        font = hb_font_create(face.face)
        let scale = Int32(face.unitsPerEm)
        hb_font_set_scale(font, scale, scale)
        var variations: [hb_variation_t] = []
        if let axis = face.weightAxis {
            variations.append(hb_variation_t(tag: fontTag("wght"), value: Float(min(axis.upperBound, max(axis.lowerBound, weight)))))
        }
        if let axis = face.opticalSizeAxis {
            variations.append(hb_variation_t(tag: fontTag("opsz"), value: Float(min(axis.upperBound, max(axis.lowerBound, opticalSize)))))
        }
        if !variations.isEmpty { hb_font_set_variations(font, variations, UInt32(variations.count)) }
    }

    deinit { hb_font_destroy(font) }

    func hasGlyph(for scalar: Unicode.Scalar) -> Bool {
        var glyph: hb_codepoint_t = 0
        return hb_font_get_nominal_glyph(font, scalar.value, &glyph) != 0 && glyph != 0
    }

    /// Ascender and descender (positive, below the baseline) in font units.
    var verticalMetrics: (ascender: Double, descender: Double) {
        var ascender: hb_position_t = 0, descender: hb_position_t = 0
        if hb_ot_metrics_get_position(font, HB_OT_METRICS_TAG_HORIZONTAL_ASCENDER, &ascender) == 0 {
            ascender = hb_position_t(face.unitsPerEm * 0.9)
        }
        if hb_ot_metrics_get_position(font, HB_OT_METRICS_TAG_HORIZONTAL_DESCENDER, &descender) == 0 {
            descender = -hb_position_t(face.unitsPerEm * 0.25)
        }
        return (Double(ascender), Double(-descender))
    }

    /// Whether `glyph` is drawn in its own colors (COLR paint/layers or a PNG bitmap) rather
    /// than as an outline in the text color.
    func isColorGlyph(_ glyph: UInt32) -> Bool {
        guard face.hasColorGlyphs else { return false }
        lock.lock()
        defer { lock.unlock() }
        if let cached = colorGlyphs[glyph] { return cached }
        var result = hb_ot_color_glyph_has_paint(face.face, glyph) != 0
            || hb_ot_color_glyph_get_layers(face.face, glyph, 0, nil, nil) > 0
        if !result, hb_ot_color_has_png(face.face) != 0, let png = hb_ot_color_glyph_reference_png(font, glyph) {
            result = hb_blob_get_length(png) > 0
            hb_blob_destroy(png)
        }
        colorGlyphs[glyph] = result
        return result
    }

    /// Glyph outline in font units (y up), cached.
    func outline(_ glyph: UInt32) -> [OutlineCommand] {
        lock.lock()
        defer { lock.unlock() }
        if let cached = outlines[glyph] { return cached }
        let collector = OutlineCollector()
        withExtendedLifetime(collector) {
            hb_font_draw_glyph(font, glyph, outlineDrawFuncs, Unmanaged.passUnretained(collector).toOpaque())
        }
        outlines[glyph] = collector.commands
        return collector.commands
    }
}

private final class OutlineCollector {
    var commands: [FontInstance.OutlineCommand] = []
}

private func collector(_ data: UnsafeMutableRawPointer?) -> OutlineCollector {
    Unmanaged<OutlineCollector>.fromOpaque(data!).takeUnretainedValue()
}

/// HarfBuzz callbacks that record a glyph outline into an `OutlineCollector`. Made
/// immutable before first use, so sharing it between threads is safe.
nonisolated(unsafe) private let outlineDrawFuncs: OpaquePointer = {
    let funcs = hb_draw_funcs_create()!
    hb_draw_funcs_set_move_to_func(funcs, { _, data, _, x, y, _ in
        collector(data).commands.append(.move(x, y))
    }, nil, nil)
    hb_draw_funcs_set_line_to_func(funcs, { _, data, _, x, y, _ in
        collector(data).commands.append(.line(x, y))
    }, nil, nil)
    hb_draw_funcs_set_quadratic_to_func(funcs, { _, data, _, cx, cy, x, y, _ in
        collector(data).commands.append(.quad(cx, cy, x, y))
    }, nil, nil)
    hb_draw_funcs_set_cubic_to_func(funcs, { _, data, _, c1x, c1y, c2x, c2y, x, y, _ in
        collector(data).commands.append(.cubic(c1x, c1y, c2x, c2y, x, y))
    }, nil, nil)
    hb_draw_funcs_set_close_path_func(funcs, { _, data, _, _ in
        collector(data).commands.append(.close)
    }, nil, nil)
    hb_draw_funcs_make_immutable(funcs)
    return funcs
}()

/// The fonts of one render: the main font plus optional fallbacks for characters the
/// main font doesn't have (e.g. Arabic or CJK). Fonts come from files or URLs. Without a
/// main font the system font is used; without fallbacks the system's color emoji font is
/// the fallback (each only if installed).
///
/// Sendable: `faces` is immutable and the instance cache is guarded by `lock`.
final class FontProvider: @unchecked Sendable {
    /// Main font first, then the fallbacks in order, then the named fonts.
    let faces: [FontFace]
    /// Index in `faces` of each named font.
    let named: [String: Int]
    /// The main font and the fallbacks: `faces` without the named fonts.
    let defaultFaceCount: Int
    private var instances: [Key: FontInstance] = [:]
    /// Caches are filled lazily; the lock keeps a provider safe to share between threads.
    private let lock = NSLock()

    private struct Key: Hashable {
        var face: Int
        var weight: Int
        var opticalSize: Int
    }

    init(main: FontFace, fallbacks: [FontFace] = [], named: [String: FontFace] = [:]) {
        let names = named.keys.sorted()
        defaultFaceCount = 1 + fallbacks.count
        faces = [main] + fallbacks + names.map { named[$0]! }
        self.named = Dictionary(uniqueKeysWithValues: names.enumerated().map { ($1, 1 + fallbacks.count + $0) })
    }

    /// The face a named font asks for; the main font for nil.
    func face(named name: String?) -> Int { name.flatMap { named[$0] } ?? 0 }

    /// Loads the main font and the fallbacks (file path, `file://` or http(s) URL, `data:` URL or base64).
    /// Without a main font (nil or blank), the system font is used; without fallbacks, the
    /// system's color emoji font is the fallback. Each only if installed.
    /// A source that names a `files` entry uses those bytes. With a `cache`, a font set loaded
    /// before (same bytes) is reused with its font instances.
    static func load(
        _ source: String?, fallbacks: [String] = [], named: [String: String] = [:], baseDirectory: URL? = nil,
        files: [String: Data] = [:], cache: RenderCache? = nil,
        systemFont: FontFace? = systemFontFace, systemEmoji: FontFace? = systemEmojiFace
    ) async throws -> FontProvider {
        let trimmed = source?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty, systemFont == nil { throw MarketingRenderError.fontRequired }
        let givenFallbacks = fallbacks.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        async let mainData: Data? = trimmed.isEmpty ? nil : fontData(trimmed, baseDirectory: baseDirectory, files: files)
        var fallbackData: [Data] = []
        for fallback in givenFallbacks {
            fallbackData.append(try await fontData(fallback, baseDirectory: baseDirectory, files: files))
        }
        var namedData: [String: Data] = [:]
        for (name, source) in named.sorted(by: { $0.key < $1.key }) {
            namedData[name] = try await fontData(source.trimmingCharacters(in: .whitespacesAndNewlines), baseDirectory: baseDirectory, files: files)
        }
        let main = try await mainData
        let loadedNamedData = namedData
        let fallbackSources = givenFallbacks
        let emoji = givenFallbacks.isEmpty ? systemEmoji : nil

        func build() throws -> FontProvider {
            func face(_ data: Data, _ source: String) throws -> FontFace {
                guard let cache else { return try FontFace(data: data, source: source) }
                return try cache.face(for: data) { try FontFace(data: data, source: source) }
            }
            var loadedFallbacks = try zip(fallbackData, fallbackSources).map { try face($0, $1) }
            if let emoji { loadedFallbacks.append(emoji) }
            guard let mainFace = try main.map({ try face($0, trimmed) }) ?? systemFont else { throw MarketingRenderError.fontRequired }
            var namedFaces: [String: FontFace] = [:]
            for (name, data) in loadedNamedData { namedFaces[name] = try face(data, named[name] ?? name) }
            return FontProvider(main: mainFace, fallbacks: loadedFallbacks, named: namedFaces)
        }
        guard let cache else { return try build() }
        // System faces are process-wide, so only whether they take part goes in the key.
        let key = RenderCache.FontSetKey(main: main, fallbacks: fallbackData, named: loadedNamedData, usesSystemEmoji: emoji != nil)
        return try cache.provider(for: key, build: build)
    }

    private static func fontData(_ source: String, baseDirectory: URL?, files: [String: Data]) async throws -> Data {
        if let data = files[source] { return data }
        guard let data = try await ResourceLoader.data(for: source, baseDirectory: baseDirectory) else {
            throw MarketingRenderError.fontNotFound(source)
        }
        return data
    }

    /// Where the system's default sans-serif font is: macOS (San Francisco, variable with
    /// `wght` and `opsz`), then Linux (fontconfig's `sans-serif`): Fedora's Noto Sans
    /// (variable), DejaVu Sans on Debian/Ubuntu, Alpine and Arch (static).
    static let systemFontPaths = [
        "/System/Library/Fonts/SFNS.ttf",
        "/usr/share/fonts/google-noto-vf/NotoSans[wght].ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
        "/usr/share/fonts/dejavu/DejaVuSans.ttf",
        "/usr/share/fonts/TTF/DejaVuSans.ttf",
    ]

    /// Where color emoji fonts are installed: macOS, then Linux packages
    /// (Debian/Ubuntu `fonts-noto-color-emoji`, Fedora `google-noto-color-emoji-fonts`,
    /// Alpine `font-noto-emoji` and Arch `noto-fonts-emoji`).
    static let systemEmojiFontPaths = [
        "/System/Library/Fonts/Apple Color Emoji.ttc",
        "/usr/share/fonts/truetype/noto/NotoColorEmoji.ttf",
        "/usr/share/fonts/google-noto-color-emoji-fonts/Noto-COLRv1.ttf",
        "/usr/share/fonts/google-noto-color-emoji-fonts/NotoColorEmoji.ttf",
        "/usr/share/fonts/noto/NotoColorEmoji.ttf",
    ]

    /// The first system text font that exists. Loaded once per process and shared by all renders.
    static let systemFontFace: FontFace? = firstFace(in: systemFontPaths) { !$0.hasColorGlyphs }

    /// The first system emoji font that exists and has color glyphs. Loaded once per
    /// process and shared by all renders.
    static let systemEmojiFace: FontFace? = firstFace(in: systemEmojiFontPaths) { $0.hasColorGlyphs }

    /// The first font among `paths` that loads and passes `accept`. Files are memory-mapped.
    static func firstFace(in paths: [String], where accept: (FontFace) -> Bool) -> FontFace? {
        for path in paths where FileManager.default.isReadableFile(atPath: path) {
            if let face = try? FontFace(mappingFile: path), accept(face) { return face }
        }
        return nil
    }

    func font(size: Double, weight: FontWeight) -> Font {
        Font(provider: self, size: size, weight: weight)
    }

    /// The face at the given weight. The optical size follows the font size; sizes are
    /// canvas pixels on an @3x layout, so a third of them is the size in points.
    func instance(face index: Int, size: Double, weight: FontWeight) -> FontInstance {
        let opticalSize = (size / 3).rounded()
        let key = Key(face: index, weight: weight.axisValue, opticalSize: faces[index].opticalSizeAxis == nil ? 0 : Int(opticalSize))
        lock.lock()
        defer { lock.unlock() }
        if let cached = instances[key] { return cached }
        let created = FontInstance(face: faces[index], weight: Double(weight.axisValue), opticalSize: opticalSize)
        instances[key] = created
        return created
    }
}

/// The main font (with its fallbacks) at one size and weight.
struct Font {
    let provider: FontProvider
    let size: Double
    let weight: FontWeight

    func instance(_ face: Int) -> FontInstance {
        provider.instance(face: face, size: size, weight: weight)
    }

    /// The same font at another weight, and at its size times `scale`.
    func with(weight: FontWeight, scale: Double = 1) -> Font {
        weight == self.weight && scale == 1 ? self : Font(provider: provider, size: size * scale, weight: weight)
    }

    /// Pixels per font unit of `face`.
    func scale(_ face: Int) -> Double {
        size / provider.faces[face].unitsPerEm
    }

    /// Main font's ascender and descender (positive) in pixels.
    var ascent: Double { instance(0).verticalMetrics.ascender * scale(0) }
    var descent: Double { instance(0).verticalMetrics.descender * scale(0) }
}

extension FontWeight {
    /// Value on the OpenType `wght` axis.
    var axisValue: Int {
        switch self {
        case .regular: return 400
        case .medium: return 500
        case .semibold: return 600
        case .bold: return 700
        case .heavy: return 800
        case .black: return 900
        }
    }
}
