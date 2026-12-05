#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Reads bytes from an http(s) URL, `file://` URL or file path. Shared by image, font and layout loading.
enum ResourceLoader {
    static let downloadTimeout: TimeInterval = 30

    /// Bytes from any supported source: http(s) URL, `data:` URL, `file://` URL, file path
    /// (absolute, `~` or relative) or raw base64. Returns nil for an empty source and for a
    /// source that is none of these; `accept` decides whether raw base64 bytes are valid.
    static func data(for source: String, baseDirectory: URL?, accept: (Data) -> Bool = { _ in true }) async throws -> Data? {
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { return nil }
        if source.lowercased().hasPrefix("data:") {
            guard let comma = source.firstIndex(of: ","),
                  source[..<comma].lowercased().contains(";base64"),
                  let data = Data(base64Encoded: String(source[source.index(after: comma)...]), options: .ignoreUnknownCharacters)
            else { return nil }
            return data
        }
        if let data = try await fetch(source, baseDirectory: baseDirectory) {
            return data
        }
        // Raw base64 as the last resort.
        if let data = Data(base64Encoded: source, options: .ignoreUnknownCharacters), !data.isEmpty, accept(data) {
            return data
        }
        return nil
    }

    /// Returns nil when `source` is not a URL and no file exists at that path, so callers
    /// can try other interpretations (e.g. base64) or report "not found".
    static func fetch(_ source: String, baseDirectory: URL?) async throws -> Data? {
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { return nil }
        let lowercased = source.lowercased()

        if lowercased.hasPrefix("http://") || lowercased.hasPrefix("https://") {
            return try await download(source)
        }
        if lowercased.hasPrefix("file://") {
            guard let url = URL(string: source), isFile(url) else { return nil }
            return try Data(contentsOf: url)
        }
        guard let url = fileURL(for: source, baseDirectory: baseDirectory) else { return nil }
        return try Data(contentsOf: url)
    }

    /// Resolves a plain path: `~` is expanded, relative paths are resolved against
    /// `baseDirectory` (if given) and then the current directory.
    static func fileURL(for path: String, baseDirectory: URL?) -> URL? {
        let expanded = expandingTilde(path)
        var candidates: [URL] = []
        if expanded.hasPrefix("/") {
            candidates.append(URL(fileURLWithPath: expanded))
        } else {
            if let baseDirectory { candidates.append(baseDirectory.appendingPathComponent(expanded)) }
            candidates.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(expanded))
        }
        return candidates.first(where: isFile)
    }

    private static func isFile(_ url: URL) -> Bool {
        #if os(WASI)
        var isDirectory = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory
        #else
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
        #endif
    }

    private static func download(_ source: String) async throws -> Data {
        #if os(WASI)
        // No URLSession on WASI: the host (e.g. the browser) fetches files and passes them as data: URLs or base64.
        throw MarketingRenderError.downloadFailed(url: source, reason: "downloads are not available on WebAssembly; pass the file as a data: URL or base64")
        #else
        guard let url = URL(string: source) else {
            throw MarketingRenderError.downloadFailed(url: source, reason: "invalid URL")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = downloadTimeout
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw MarketingRenderError.downloadFailed(url: source, reason: "HTTP \(http.statusCode)")
            }
            return data
        } catch let error as MarketingRenderError {
            throw error
        } catch {
            throw MarketingRenderError.downloadFailed(url: source, reason: error.localizedDescription)
        }
        #endif
    }
}
