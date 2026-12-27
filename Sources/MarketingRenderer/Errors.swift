#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

public enum MarketingRenderError: Error, Equatable, CustomStringConvertible, LocalizedError {
    case layoutNotFound(String)
    case contentNotFound(String)
    case invalidLayout(String)
    case invalidContent(String)
    case invalidSize(width: Int, height: Int)
    case invalidColor(String)
    case imageNotFound(String)
    case downloadFailed(url: String, reason: String)
    case imageDecodeFailed(String)
    case imageTooLarge(source: String, width: Int, height: Int)
    case bezelScreenNotFound(String)
    case bezelScreenInvalid(source: String, reason: String)
    case fontRequired
    case fontNotFound(String)
    case invalidFont(String)
    case invalidQuality(Double)
    case outputWriteFailed(path: String, reason: String)
    case renderFailed(String)
    case manifestNotFound(String)
    case invalidManifest(String)

    public var description: String {
        switch self {
        case .layoutNotFound(let source):
            return "Layout not found: \"\(source)\". Use a file path, file:// URL or http(s) URL."
        case .contentNotFound(let path):
            return "Cannot read the content file at \(path)."
        case .invalidLayout(let message):
            return "Invalid layout: \(message)"
        case .invalidContent(let message):
            return "Invalid content: \(message)"
        case .invalidSize(let width, let height):
            return "Invalid size \(width)x\(height). Width and height must be between \(RenderLimits.minDimension) and \(RenderLimits.maxDimension) pixels."
        case .invalidColor(let value):
            return "Invalid color \"\(value)\". Use #RRGGBB or #RGB."
        case .imageNotFound(let value):
            return "Image not found or not recognized: \"\(value.prefix(80))\(value.count > 80 ? "…" : "")\". Use an http(s) URL, file path, file:// URL, data: URL or base64."
        case .downloadFailed(let url, let reason):
            return "Could not download \(url): \(reason)"
        case .imageDecodeFailed(let source):
            return "Could not decode image from \(source). Supported formats: PNG and JPEG."
        case .imageTooLarge(let source, let width, let height):
            let megapixels = RenderLimits.maxImagePixels / 1_000_000
            return "Image \(source.prefix(80)) is \(width)x\(height) pixels; images may have at most \(megapixels) megapixels. Scale it down first."
        case .bezelScreenNotFound(let source):
            return "Bezel \(source.prefix(80)) has no transparent screen area enclosed by the frame at its center."
        case .bezelScreenInvalid(let source, let reason):
            return "Bezel \(source.prefix(80)) has invalid screen data (PNG text \"\(BezelScreen.keyword)\"): \(reason)."
        case .fontRequired:
            return "No font given and no system font found: pass a TrueType/OpenType font file (variable fonts supported) as a path or URL."
        case .fontNotFound(let source):
            return "Font not found: \"\(source.prefix(80))\". Use a file path, file:// URL, http(s) URL, data: URL or base64."
        case .invalidFont(let source):
            return "Could not read a TrueType/OpenType font from \(source.prefix(80))."
        case .invalidQuality(let value):
            return "Invalid JPEG quality \(value). Use a value between 0 and 1."
        case .outputWriteFailed(let path, let reason):
            return "Could not write \(path): \(reason)"
        case .renderFailed(let message):
            return "Render failed: \(message)"
        case .manifestNotFound(let path):
            return "Cannot read the batch manifest at \(path)."
        case .invalidManifest(let message):
            return "Invalid batch manifest: \(message)"
        }
    }

    public var errorDescription: String? { description }
}

public enum RenderLimits {
    public static let minDimension = 100
    public static let maxDimension = 8000
    /// Largest decoded image (screenshot, background, bezel, laurel), checked from the file
    /// header before any pixel is decoded, so a small file that expands to a huge image
    /// (a "decompression bomb") is rejected without allocating its pixels. 268 MP is a
    /// 16384×16384 image, larger than any camera photo (200 MP sensors included); one such
    /// image takes 1 GiB as RGBA.
    public static let maxImagePixels = 16384 * 16384
    /// Largest layer a device (screenshot, frame and shadow) is drawn on before it is
    /// composited: 100 MP (400 MB as RGBA), well above an 8000×8000 canvas.
    public static let maxLayerPixels = 100_000_000
}
