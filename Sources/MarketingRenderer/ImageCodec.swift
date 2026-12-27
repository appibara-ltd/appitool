import CStb
#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// Output format of a rendered marketing image.
public enum MarketingImageFormat: String, CaseIterable, Sendable {
    /// JPEG (`--quality` applies). The background must be opaque.
    case jpeg
    /// PNG: RGB without an alpha channel when `bg_color` is opaque (App Store Connect
    /// rejects headers with alpha), RGBA when `bg_color` has transparency.
    case png

    /// Extension of default output file names.
    public var fileExtension: String {
        switch self {
        case .jpeg: return "jpg"
        case .png: return "png"
        }
    }
}

/// PNG/JPEG decoding and JPEG/PNG encoding with the vendored stb libraries.
enum ImageCodec {
    /// Decodes PNG or JPEG data into a premultiplied sRGB RGBA image, applying the JPEG EXIF
    /// orientation. An embedded color profile (e.g. Display P3) is converted to sRGB; images
    /// without one are taken as sRGB.
    ///
    /// The size is read from the header first: images over `RenderLimits.maxImagePixels`
    /// are rejected before their pixels are allocated.
    static func decode(_ data: Data, from source: String) throws -> RasterImage {
        guard let size = dimensions(of: data) else {
            throw MarketingRenderError.imageDecodeFailed(source)
        }
        // Overflow counts as too large: width * height can exceed Int where it is 32-bit (wasm32).
        let pixels = size.width.multipliedReportingOverflow(by: size.height)
        guard !pixels.overflow, pixels.partialValue <= RenderLimits.maxImagePixels else {
            throw MarketingRenderError.imageTooLarge(source: source, width: size.width, height: size.height)
        }
        var width: Int32 = 0, height: Int32 = 0, channels: Int32 = 0
        let profile = ColorProfile.embeddedICC(in: data).flatMap(ColorProfile.conversion(for:))
        let orientation = exifOrientation(of: data)
        let decoded: RasterImage? = data.withUnsafeBytes { bytes -> RasterImage? in
            guard let base = bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count > 0, bytes.count <= Int(Int32.max),
                  let pixels = stbi_load_from_memory(base, Int32(bytes.count), &width, &height, &channels, 4)
            else { return nil }
            defer { stbi_image_free(pixels) }
            guard width > 0, height > 0 else { return nil }
            profile?.apply(to: pixels, count: Int(width) * Int(height) * 4)
            // Premultiplies and applies the EXIF orientation in one pass, so only one copy
            // of the pixels exists next to stb's buffer.
            return premultipliedAndOriented(pixels, width: Int(width), height: Int(height), orientation: orientation)
        }
        guard let image = decoded else {
            throw MarketingRenderError.imageDecodeFailed(source)
        }
        return image
    }

    /// Width and height from a PNG or JPEG header without decoding pixels; nil when the data
    /// is neither (or is too large for stb to read).
    static func dimensions(of data: Data) -> (width: Int, height: Int)? {
        var width: Int32 = 0, height: Int32 = 0, channels: Int32 = 0
        let found = data.withUnsafeBytes { bytes -> Bool in
            guard let base = bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count > 0, bytes.count <= Int(Int32.max) else {
                return false
            }
            return stbi_info_from_memory(base, Int32(bytes.count), &width, &height, &channels) != 0
        }
        guard found, width > 0, height > 0 else { return nil }
        return (Int(width), Int(height))
    }

    /// Premultiplied copy of straight RGBA `pixels`, turned upright for the EXIF `orientation`.
    static func premultipliedAndOriented(
        _ pixels: UnsafeMutablePointer<UInt8>, width w: Int, height h: Int, orientation: Int
    ) -> RasterImage {
        let swaps = orientation >= 5
        let newWidth = swaps ? h : w, newHeight = swaps ? w : h
        var result = [UInt8](repeating: 0, count: newWidth * newHeight * 4)
        result.withUnsafeMutableBufferPointer { target in
            for y in 0..<newHeight {
                for x in 0..<newWidth {
                    let (sx, sy) = sourcePixel(x: x, y: y, width: w, height: h, orientation: orientation)
                    let from = (sy * w + sx) * 4, to = (y * newWidth + x) * 4
                    let alpha = Int(pixels[from + 3])
                    if alpha == 255 {
                        target[to] = pixels[from]; target[to + 1] = pixels[from + 1]
                        target[to + 2] = pixels[from + 2]; target[to + 3] = 255
                    } else if alpha > 0 {
                        target[to] = UInt8((Int(pixels[from]) * alpha + 127) / 255)
                        target[to + 1] = UInt8((Int(pixels[from + 1]) * alpha + 127) / 255)
                        target[to + 2] = UInt8((Int(pixels[from + 2]) * alpha + 127) / 255)
                        target[to + 3] = UInt8(alpha)
                    }
                }
            }
        }
        return RasterImage(width: newWidth, height: newHeight, pixels: result)
    }

    /// Source pixel of output pixel (x, y) for an EXIF orientation of a `width`×`height` image.
    private static func sourcePixel(x: Int, y: Int, width w: Int, height h: Int, orientation: Int) -> (Int, Int) {
        switch orientation {
        case 2: return (w - 1 - x, y)
        case 3: return (w - 1 - x, h - 1 - y)
        case 4: return (x, h - 1 - y)
        case 5: return (y, x)
        case 6: return (y, h - 1 - x)
        case 7: return (w - 1 - y, h - 1 - x)
        case 8: return (w - 1 - y, x)
        default: return (x, y)
        }
    }

    /// JPEG data of an opaque image (alpha is dropped). `quality` is 0...1.
    static func encodeJPEG(_ image: RasterImage, quality: Double) throws -> Data {
        let rgb = rgbBytes(image)
        let level = Int32(max(1, min(100, (quality * 100).rounded())))
        let output = try write { context in
            rgb.withUnsafeBufferPointer { buffer in
                stbi_write_jpg_to_func(appendOutput, context, Int32(image.width), Int32(image.height), 3, buffer.baseAddress, level)
            }
        }
        return output
    }

    /// PNG data of an opaque image: RGB, no alpha channel (alpha is dropped).
    static func encodeOpaquePNG(_ image: RasterImage) throws -> Data {
        let rgb = rgbBytes(image)
        return try write { context in
            rgb.withUnsafeBufferPointer { buffer in
                stbi_write_png_to_func(appendOutput, context, Int32(image.width), Int32(image.height), 3, buffer.baseAddress, image.width * 3)
            }
        }
    }

    /// PNG data (straight alpha).
    static func encodePNG(_ image: RasterImage) throws -> Data {
        let straight = straightPixels(image)
        return try write { context in
            straight.withUnsafeBytes { buffer in
                stbi_write_png_to_func(appendOutput, context, Int32(image.width), Int32(image.height), 4, buffer.baseAddress, image.width * 4)
            }
        }
    }

    /// The image's RGBA pixels with straight (not premultiplied) alpha.
    static func straightPixels(_ image: RasterImage) -> Data {
        var straight = Data(image.pixels)
        straight.withUnsafeMutableBytes { straight in
            for index in stride(from: 0, to: straight.count, by: 4) {
                let alpha = Int(straight[index + 3])
                guard alpha > 0 && alpha < 255 else { continue }
                for channel in 0..<3 {
                    straight[index + channel] = UInt8(min(255, (Int(straight[index + channel]) * 255 + alpha / 2) / alpha))
                }
            }
        }
        return straight
    }

    // MARK: - Helpers

    fileprivate final class Output {
        var data = Data()
    }

    /// Runs an stb writer with a context that `appendOutput` collects the bytes into.
    private static func write(_ body: (UnsafeMutableRawPointer) -> Int32) throws -> Data {
        let output = Output()
        let result = body(Unmanaged.passUnretained(output).toOpaque())
        withExtendedLifetime(output) {}
        guard result != 0, !output.data.isEmpty else {
            throw MarketingRenderError.renderFailed("could not encode the image")
        }
        return output.data
    }

    private static func rgbBytes(_ image: RasterImage) -> [UInt8] {
        var rgb = [UInt8](repeating: 0, count: image.width * image.height * 3)
        image.pixels.withUnsafeBufferPointer { source in
            rgb.withUnsafeMutableBufferPointer { target in
                for index in 0..<(image.width * image.height) {
                    target[index * 3] = source[index * 4]
                    target[index * 3 + 1] = source[index * 4 + 1]
                    target[index * 3 + 2] = source[index * 4 + 2]
                }
            }
        }
        return rgb
    }

    /// EXIF orientation (1...8) of JPEG data; 1 when there is none.
    static func exifOrientation(of data: Data) -> Int {
        let bytes = [UInt8](data.prefix(256 * 1024))
        guard bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return 1 }
        var offset = 2
        while offset + 4 <= bytes.count {
            guard bytes[offset] == 0xFF else { return 1 }
            let marker = bytes[offset + 1]
            if marker == 0xD8 || (0xD0...0xD7).contains(marker) || marker == 0x01 { offset += 2; continue }
            if marker == 0xDA || marker == 0xD9 { return 1 } // image data starts: no EXIF before it
            let length = Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
            let segment = offset + 4
            if marker == 0xE1, length >= 8, segment + 6 <= bytes.count,
               Array(bytes[segment..<segment + 6]) == [0x45, 0x78, 0x69, 0x66, 0, 0] {
                return tiffOrientation(bytes, start: segment + 6, end: min(bytes.count, offset + 2 + length))
            }
            offset += 2 + length
        }
        return 1
    }

    private static func tiffOrientation(_ bytes: [UInt8], start: Int, end: Int) -> Int {
        guard start + 8 <= end else { return 1 }
        let little = bytes[start] == 0x49
        func u16(_ at: Int) -> Int {
            guard at + 2 <= end else { return 0 }
            return little ? Int(bytes[at]) | Int(bytes[at + 1]) << 8 : Int(bytes[at]) << 8 | Int(bytes[at + 1])
        }
        func u32(_ at: Int) -> Int {
            guard at + 4 <= end else { return 0 }
            return little ? u16(at) | u16(at + 2) << 16 : u16(at) << 16 | u16(at + 2)
        }
        let ifd = start + u32(start + 4)
        let count = u16(ifd)
        for entry in 0..<count {
            let at = ifd + 2 + entry * 12
            if u16(at) == 0x0112 {
                let value = u16(at + 8)
                return (1...8).contains(value) ? value : 1
            }
        }
        return 1
    }
}

/// stb write callback: appends the bytes to the `ImageCodec.Output` passed as context.
private func appendOutput(_ context: UnsafeMutableRawPointer?, _ bytes: UnsafeMutableRawPointer?, _ size: Int32) {
    guard let context, let bytes, size > 0 else { return }
    let output = Unmanaged<ImageCodec.Output>.fromOpaque(context).takeUnretainedValue()
    output.data.append(bytes.assumingMemoryBound(to: UInt8.self), count: Int(size))
}
