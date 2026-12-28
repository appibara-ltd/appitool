import Foundation
import libwebp
@testable import MarketingRenderer
import Testing
@testable import appitool

@Suite("KokoNo Photos")
struct KokonoPhotoTests {
    private func size(ofWebP data: Data) -> [Int32]? {
        var width: Int32 = 0, height: Int32 = 0
        let isValid = data.withUnsafeBytes { WebPGetInfo($0.bindMemory(to: UInt8.self).baseAddress, $0.count, &width, &height) }
        return isValid == 0 ? nil : [width, height]
    }

    private func firstPixel(ofWebP data: Data) throws -> [UInt8] {
        var width: Int32 = 0, height: Int32 = 0
        let pixels = data.withUnsafeBytes { WebPDecodeRGBA($0.bindMemory(to: UInt8.self).baseAddress, $0.count, &width, &height) }
        defer { WebPFree(pixels) }
        return Array(UnsafeBufferPointer(start: try #require(pixels), count: 4))
    }

    @Test("A large PNG becomes a WebP of at most 2048 pixels; transparent areas become white")
    func convertsPNG() throws {
        let png = try ImageCodec.encodePNG(RasterImage(width: 3000, height: 1500))
        let photo = try KokonoPhoto.prepared(png, source: "a.png")
        #expect(size(ofWebP: photo) == [2048, 1024])
        #expect(try firstPixel(ofWebP: photo).allSatisfy { $0 >= 254 })
    }

    @Test("JPEG and WebP files are converted too, and small photos are not enlarged")
    func convertsJPEGAndWebP() throws {
        let red = RasterImage(width: 300, height: 200, color: (255, 0, 0, 255))
        let photo = try KokonoPhoto.prepared(try ImageCodec.encodeJPEG(red, quality: 0.9), source: "a.jpg")
        #expect(size(ofWebP: photo) == [300, 200])
        let again = try KokonoPhoto.prepared(photo, source: "a.webp")
        #expect(size(ofWebP: again) == [300, 200])
        let pixel = try firstPixel(ofWebP: again)
        #expect(pixel[0] > 240 && pixel[1] < 15 && pixel[2] < 15)
    }

    @Test("A file over 3 MB shrinks below it")
    func shrinks() throws {
        // Noise is the hardest to compress.
        var seed: UInt32 = 1
        let pixels = (0..<1200 * 1200 * 4).map { index -> UInt8 in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return index % 4 == 3 ? 255 : UInt8(truncatingIfNeeded: seed >> 24)
        }
        let png = try ImageCodec.encodeOpaquePNG(RasterImage(width: 1200, height: 1200, pixels: pixels))
        #expect(png.count > KokonoPhoto.maxBytes)
        let photo = try KokonoPhoto.prepared(png, source: "noise.png")
        #expect(photo.count <= KokonoPhoto.maxBytes)
        #expect(size(ofWebP: photo) != nil)
        // The server takes 3 MB, with encryption.
        #expect(try KokonoPhoto.seal(photo).file.count <= 3 * 1024 * 1024)
    }

    @Test("GIFs keep their animation, so they must be small enough already")
    func gif() throws {
        let largest = Data("GIF89a".utf8) + Data(count: KokonoPhoto.maxBytes - 6)
        #expect(try KokonoPhoto.prepared(largest, source: "a.gif") == largest)
        #expect(throws: KokonoPhoto.PhotoError.tooLarge(limit: "3 MB")) {
            try KokonoPhoto.prepared(largest + Data(count: 1), source: "a.gif")
        }
    }

    @Test("Damaged and unknown files are refused")
    func refuses() {
        for start in [Data([0x89, 0x50, 0x4E, 0x47]), Data([0xFF, 0xD8, 0xFF]), Data("RIFF1234WEBP".utf8)] {
            #expect(throws: KokonoPhoto.PhotoError.damaged) { try KokonoPhoto.prepared(start + Data(count: 50), source: "a") }
        }
        for data in [Data(), Data("RIFF1234WAVEfmt ".utf8)] {
            #expect(throws: KokonoPhoto.PhotoError.unknownType) { try KokonoPhoto.prepared(data, source: "a") }
        }
    }
}
