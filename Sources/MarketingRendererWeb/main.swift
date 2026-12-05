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
/// - `render(layout, content, options?) -> Promise<{ jpeg: Uint8Array, warnings: string[], textColors: Record<string, string> }>`
/// - `schema(type?) -> { path, type, description }[]` (`type`: "layout" or "content"; both when omitted)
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
api["schema"] = JSClosure { arguments in
    MarketingWeb.schema(arguments.first?.string)
}.jsValue
JSObject.global["appitoolMarketing"] = api.jsValue

enum MarketingWeb {
    /// `layout` and `content` are JSON strings. Images in the content are `data:` URLs, raw
    /// base64, or names of `options.files` entries; there is no file system or network.
    ///
    /// options: `font` and `fallbackFonts` (Uint8Array, `data:` URL or base64; `font` is
    /// required, there is no system font), `files` (name → Uint8Array), `textColor` (hex),
    /// `quality` (0...1, default 0.9), `rightToLeft` (boolean).
    static func render(_ arguments: [JSValue]) async throws -> JSValue {
        guard arguments.count >= 2, let layoutJSON = arguments[0].string, let contentJSON = arguments[1].string else {
            throw JSException(message: "render(layout, content, options?): layout and content must be JSON strings")
        }
        let options = arguments.count > 2 ? arguments[2].object : nil

        let layout = try MarketingLayout.decode(from: Data(layoutJSON.utf8))
        var content = try MarketingContent.decode(from: Data(contentJSON.utf8))
        if let files = options?.files.object {
            content = try substitutingFiles(in: content, files: files)
        }

        let quality = options?.quality.number ?? 0.9
        guard (0...1).contains(quality) else { throw MarketingRenderError.invalidQuality(quality) }
        let renderOptions = RenderOptions(
            font: try options.flatMap { try fontSource($0.font, name: "font") },
            fallbackFonts: try fallbackFonts(options?.fallbackFonts),
            textColor: options?.textColor.string,
            jpegQuality: quality,
            rightToLeft: options?.rightToLeft.boolean ?? false
        )
        let result = try await renderMarketingImage(layout: layout, content: content, options: renderOptions)

        let response = JSObject()
        response["jpeg"] = JSTypedArray<UInt8>(Array(result.jpegData)).jsValue
        response["warnings"] = result.warnings.map(\.description).jsValue
        let colors = JSObject()
        for (field, color) in result.textColors { colors[field] = color.description.jsValue }
        response["textColors"] = colors.jsValue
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

    /// Replaces image paths that name an `options.files` entry with that file as a `data:` URL.
    private static func substitutingFiles(in content: MarketingContent, files: JSObject) throws -> MarketingContent {
        func resolve(_ path: String) throws -> String {
            guard !path.isEmpty, !files[path].isUndefined else { return path }
            return try dataURL(files[path], name: "files[\"\(path)\"]")
        }
        var content = content
        for index in content.images.indices {
            content.images[index].path = try resolve(content.images[index].path)
            content.images[index].bezel = try resolve(content.images[index].bezel)
        }
        content.bgImage.path = try resolve(content.bgImage.path)
        content.bezel.path = try resolve(content.bezel.path)
        content.laurel.leading = try resolve(content.laurel.leading)
        content.laurel.trailing = try resolve(content.laurel.trailing)
        return content
    }

    private static func fallbackFonts(_ value: JSValue?) throws -> [String] {
        guard let array = value?.object, let length = array.length.number else { return [] }
        return try (0..<Int(length)).compactMap { try fontSource(array[$0], name: "fallbackFonts[\($0)]") }
    }

    /// A font as the renderer takes it: strings pass through, bytes become a `data:` URL.
    private static func fontSource(_ value: JSValue, name: String) throws -> String? {
        if value.isUndefined || value.isNull { return nil }
        if let string = value.string { return string }
        return try dataURL(value, name: name)
    }

    /// Strings pass through (`data:` URL or base64); a Uint8Array becomes a base64 `data:` URL.
    private static func dataURL(_ value: JSValue, name: String) throws -> String {
        if let string = value.string { return string }
        guard let object = value.object, let bytes = JSTypedArray<UInt8>(from: .object(object)) else {
            throw JSException(message: "\(name) must be a Uint8Array, a data: URL or base64")
        }
        let data = bytes.withUnsafeBytes { Data(buffer: $0) }
        return "data:application/octet-stream;base64," + data.base64EncodedString()
    }
}
#endif
