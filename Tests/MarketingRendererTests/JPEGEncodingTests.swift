import Foundation
import Testing
@testable import MarketingRenderer

/// The (horizontal, vertical) sampling factors of each component in the JPEG's
/// start-of-frame segment, or nil when there is none.
private func samplingFactors(of jpeg: Data) -> [(horizontal: UInt8, vertical: UInt8)]? {
    let bytes = [UInt8](jpeg)
    guard bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }
    var index = 2
    while index + 4 <= bytes.count, bytes[index] == 0xFF {
        let marker = bytes[index + 1]
        let length = Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
        // SOF0...SOF3: [length 2][precision 1][height 2][width 2][count 1] then 3 bytes per component.
        if (0xC0...0xC3).contains(marker) {
            let countIndex = index + 9
            guard countIndex < bytes.count else { return nil }
            let count = Int(bytes[countIndex])
            guard countIndex + count * 3 < bytes.count else { return nil }
            return (0..<count).map { component in
                let factors = bytes[countIndex + 2 + component * 3]
                return (factors >> 4, factors & 0x0F)
            }
        }
        index += 2 + length
    }
    return nil
}

@Suite struct JPEGEncodingTests {
    /// stb_image_write subsamples chroma (4:2:0) at quality <= 90; the vendored copy is
    /// patched to always write 4:4:4 so colored text and edges stay sharp. This fails if
    /// `Sources/CStb/stb_image_write.h` is replaced without re-applying the patch.
    @Test(arguments: [0.1, 0.5, 0.9, 1.0])
    func jpegsKeepFullChromaResolution(quality: Double) throws {
        let image = RasterImage(width: 32, height: 32, pixels: [UInt8](repeating: 128, count: 32 * 32 * 4))
        let jpeg = try ImageCodec.encodeJPEG(image, quality: quality)
        let factors = try #require(samplingFactors(of: jpeg))
        #expect(factors.count == 3)
        let horizontal: [UInt8] = factors.map(\.horizontal)
        let vertical: [UInt8] = factors.map(\.vertical)
        #expect(horizontal == [1, 1, 1], "expected 4:4:4 (every component sampled 1x1)")
        #expect(vertical == [1, 1, 1], "expected 4:4:4 (every component sampled 1x1)")
    }
}
