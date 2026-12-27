// JavaScript entry point for MarketingRenderer on WebAssembly (browser or Node.js).
// Build: swift package --swift-sdk <wasm sdk> js --product MarketingRendererWeb -c release
// Other platforms compile an empty program, so `swift build` keeps working everywhere.
#if os(WASI)
import FoundationEssentials
import JavaScriptEventLoop
import JavaScriptKit
import MarketingRenderer

JavaScriptEventLoop.installGlobalExecutor()

/// `globalThis.appitoolMarketing`:
/// - `render(layout, content, options?) -> Promise<{ image: Uint8Array, format: "jpeg" | "png" | "rgba", width: number, height: number, jpeg?: Uint8Array, warnings: string[], textColors: Record<string, string>, timings: { stage, ms }[] }>`
///   (`jpeg` is the same bytes as `image`, set only for JPEG output)
/// - `schema(type?) -> { path, type, description }[]` (`type`: "layout" or "content"; both when omitted)
/// - `clearCache()`: drops the decoded images and fonts kept between renders
let api = JSObject()
api["render"] = JSClosure.async { (arguments: sending [JSValue]) async throws(JSException) -> JSValue in
    do {
        return try await MarketingWeb.render(arguments)
    } catch let error as JSException {
        throw error
    } catch {
        throw JSException(message: String(describing: error))
    }
}.jsValue
api["clearCache"] = JSClosure { _ in
    MarketingWeb.cache.removeAll()
    return .undefined
}.jsValue
api["schema"] = JSClosure { arguments in
    MarketingWeb.schema(arguments.first?.string)
}.jsValue
JSObject.global["appitoolMarketing"] = api.jsValue

enum MarketingWeb {
    /// Decoded images, frame analyses and fonts kept between renders, keyed by their bytes:
    /// an editor re-rendering the same files decodes each of them once.
    static let cache = RenderCache()

    /// `layout` and `content` are JSON strings. Images in the content are `data:` URLs, raw
    /// base64, or names of `options.files` entries; there is no file system or network.
    ///
    /// options: `font` and `fallbackFonts` (Uint8Array, `data:` URL or base64; `font` is
    /// required, there is no system font), `fonts` (name → font, for spans and layouts that
    /// name one), `files` (name → Uint8Array), `textColor` (hex),
    /// `quality` (0...1, default 0.9), `format` ("jpeg" or "png", default "jpeg"),
    /// `rawPixels` (boolean: `image` is then straight RGBA pixels, for showing it right away),
    /// `rightToLeft` (boolean).
    static func render(_ arguments: [JSValue]) async throws -> JSValue {
        guard arguments.count >= 2, let layoutJSON = arguments[0].string, let contentJSON = arguments[1].string else {
            throw JSException(message: "render(layout, content, options?): layout and content must be JSON strings")
        }
        let options = arguments.count > 2 ? arguments[2].object : nil

        let layout = try MarketingLayout.decode(from: Data(layoutJSON.utf8))
        let content = try MarketingContent.decode(from: Data(contentJSON.utf8))
        var files = try fileBytes(options?.files.object)

        let quality = options?.quality.number ?? 0.9
        guard (0...1).contains(quality) else { throw MarketingRenderError.invalidQuality(quality) }
        let formatName = options?.format.string ?? "jpeg"
        guard let format = MarketingImageFormat(rawValue: formatName.lowercased()) else {
            throw JSException(message: "render: options.format must be \"jpeg\" or \"png\", got \"\(formatName)\"")
        }
        let isRaw = options?.rawPixels.boolean ?? false
        var font: String?
        if let options { font = try fontSource(options.font, name: "font", files: &files) }
        let fallbacks = try fallbackFonts(options?.fallbackFonts, files: &files)
        let named = try namedFonts(options?.fonts.object, files: &files)
        let renderOptions = RenderOptions(
            font: font,
            fallbackFonts: fallbacks,
            fonts: named,
            textColor: options?.textColor.string,
            jpegQuality: quality,
            format: format,
            rightToLeft: options?.rightToLeft.boolean ?? false,
            files: files,
            cache: cache,
            rawPixels: isRaw
        )
        let result = try await renderMarketingImage(layout: layout, content: content, options: renderOptions)

        let response = JSObject()
        let image = result.imageData.withUnsafeBytes { JSTypedArray<UInt8>(buffer: $0.bindMemory(to: UInt8.self)).jsValue }
        response["image"] = image
        response["format"] = (isRaw ? "rgba" : result.format.rawValue).jsValue
        response["width"] = content.width.jsValue
        response["height"] = content.height.jsValue
        if result.format == .jpeg, !isRaw { response["jpeg"] = image }
        response["warnings"] = result.warnings.map(\.description).jsValue
        let colors = JSObject()
        for (field, color) in result.textColors { colors[field] = color.description.jsValue }
        response["textColors"] = colors.jsValue
        response["timings"] = result.timings.map { timing -> JSValue in
            let object = JSObject()
            object["stage"] = timing.stage.jsValue
            object["ms"] = timing.milliseconds.jsValue
            return object.jsValue
        }.jsValue
        return response.jsValue
    }

    static func schema(_ type: String?) -> JSValue {
        let documents = type.flatMap(MarketingSchema.Document.init(rawValue:)).map { [$0] } ?? MarketingSchema.Document.allCases
        let fields = documents.flatMap { document in
            MarketingSchema.fields(for: document).map { field -> JSValue in
                let object = JSObject()
                object["document"] = document.rawValue.jsValue
                object["path"] = field.path.jsValue
                object["type"] = field.type.jsValue
                object["description"] = field.description.jsValue
                return object.jsValue
            }
        }
        return fields.jsValue
    }

    /// `options.files` as bytes. Image paths that name an entry use them directly (no base64).
    private static func fileBytes(_ files: JSObject?) throws -> [String: Data] {
        guard let files, let keys = JSObject.global.Object.keys(files).object,
              let count = keys.length.number else { return [:] }
        var result: [String: Data] = [:]
        for index in 0..<Int(count) {
            guard let name = keys[index].string, !name.isEmpty else { continue }
            let value = files[name]
            if let string = value.string {
                // A data: URL or base64 string under a name still works as before.
                result[name] = try decodedString(string, name: "files[\"\(name)\"]")
            } else {
                result[name] = try bytes(value, name: "files[\"\(name)\"]")
            }
        }
        return result
    }

    private static func fallbackFonts(_ value: JSValue?, files: inout [String: Data]) throws -> [String] {
        guard let array = value?.object, let length = array.length.number else { return [] }
        return try (0..<Int(length)).compactMap { try fontSource(array[$0], name: "fallbackFonts[\($0)]", files: &files) }
    }

    private static func namedFonts(_ fonts: JSObject?, files: inout [String: Data]) throws -> [String: String] {
        guard let fonts, let keys = JSObject.global.Object.keys(fonts).object, let count = keys.length.number else { return [:] }
        var result: [String: String] = [:]
        for index in 0..<Int(count) {
            guard let name = keys[index].string else { continue }
            result[name] = try fontSource(fonts[name], name: "fonts[\"\(name)\"]", files: &files)
        }
        return result
    }

    /// A font as the renderer takes it: strings pass through, bytes go into `files` under a
    /// reserved name (no base64 round trip).
    private static func fontSource(_ value: JSValue, name: String, files: inout [String: Data]) throws -> String? {
        if value.isUndefined || value.isNull { return nil }
        if let string = value.string { return string }
        let key = "\u{0}\(name)"
        files[key] = try bytes(value, name: name)
        return key
    }

    private static func bytes(_ value: JSValue, name: String) throws -> Data {
        guard let object = value.object, let array = JSTypedArray<UInt8>(from: .object(object)) else {
            throw JSException(message: "\(name) must be a Uint8Array, a data: URL or base64")
        }
        return array.withUnsafeBytes { Data(buffer: $0) }
    }

    /// A `data:` URL or raw base64 string as bytes.
    private static func decodedString(_ string: String, name: String) throws -> Data {
        let payload = string.hasPrefix("data:") ? string.split(separator: ",", maxSplits: 1).last.map(String.init) ?? "" : string
        guard let data = Data(base64Encoded: payload, options: .ignoreUnknownCharacters), !data.isEmpty else {
            throw JSException(message: "\(name) must be a Uint8Array, a data: URL or base64")
        }
        return data
    }
}
#endif
