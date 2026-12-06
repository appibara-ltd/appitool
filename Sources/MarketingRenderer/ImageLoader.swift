#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// Loads images from any of the supported sources:
/// http(s) URL, `data:` URL, `file://` URL, file path (absolute, `~` or relative) or raw base64.
enum ImageLoader {
    /// Returns nil for an empty source. A source that names a `files` entry uses those bytes.
    /// With a `cache`, bytes decoded before are not decoded again.
    static func load(
        _ source: String, baseDirectory: URL?, files: [String: Data] = [:], cache: RenderCache? = nil
    ) async throws -> RasterImage? {
        try await loadWithData(source, baseDirectory: baseDirectory, files: files, cache: cache)?.image
    }

    /// The image and the bytes it was decoded from (the cache key for frame analysis).
    static func loadWithData(
        _ source: String, baseDirectory: URL?, files: [String: Data] = [:], cache: RenderCache? = nil
    ) async throws -> (image: RasterImage, data: Data)? {
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { return nil }
        if let data = files[source] {
            return (try decode(data, from: source, cache: cache), data)
        }
        // Raw base64 counts as an image when it has a PNG or JPEG header; reading the header
        // is enough, so the pixels are decoded only once, below.
        guard let data = try await ResourceLoader.data(for: source, baseDirectory: baseDirectory, accept: { ImageCodec.dimensions(of: $0) != nil }) else {
            throw MarketingRenderError.imageNotFound(source)
        }
        let label: String
        if source.lowercased().hasPrefix("data:") {
            label = "data URL"
        } else {
            label = ResourceLoader.fileURL(for: source, baseDirectory: baseDirectory)?.path
                ?? URL(string: source).flatMap { $0.isFileURL ? $0.path : nil }
                ?? (source.contains("/") || source.contains(".") && source.count < 300 ? source : "base64")
        }
        return (try decode(data, from: label, cache: cache), data)
    }

    private static func decode(_ data: Data, from label: String, cache: RenderCache?) throws -> RasterImage {
        guard let cache else { return try decode(data, from: label) }
        return try cache.image(for: data) { try decode(data, from: label) }
    }

    /// Decodes PNG or JPEG data, applying the EXIF orientation.
    static func decode(_ data: Data, from source: String) throws -> RasterImage {
        try ImageCodec.decode(data, from: source)
    }
}
