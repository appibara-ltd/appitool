#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// A picture for encoders outside this module: upright and in sRGB, without the metadata of its file.
public struct Photo {
    private let image: RasterImage

    /// Decodes a PNG or JPEG. `source` names the file in errors.
    public init(pngOrJPEG data: Data, source: String) throws {
        image = try ImageCodec.decode(data, from: source)
    }

    /// Copies `width * height` pixels of straight (not premultiplied) RGBA.
    public init(rgba pixels: UnsafeMutablePointer<UInt8>, width: Int, height: Int) {
        image = ImageCodec.premultipliedAndOriented(pixels, width: width, height: height, orientation: 1)
    }

    /// RGB pixels on white, with a longest side of at most `maxLength`. Never enlarged.
    public func rgb(maxLength: Int) -> (pixels: [UInt8], width: Int, height: Int) {
        let scale = min(1, Double(maxLength) / Double(max(image.width, image.height)))
        let scaled = image.downscaled(
            width: Int((Double(image.width) * scale).rounded()), height: Int((Double(image.height) * scale).rounded())
        )
        var rgb = [UInt8](repeating: 0, count: scaled.width * scaled.height * 3)
        scaled.pixels.withUnsafeBufferPointer { source in
            rgb.withUnsafeMutableBufferPointer { target in
                for index in 0..<(scaled.width * scaled.height) {
                    let white = 255 - Int(source[index * 4 + 3])
                    for channel in 0..<3 {
                        target[index * 3 + channel] = UInt8(min(255, Int(source[index * 4 + channel]) + white))
                    }
                }
            }
        }
        return (rgb, scaled.width, scaled.height)
    }
}
