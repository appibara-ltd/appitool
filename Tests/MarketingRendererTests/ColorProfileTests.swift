import Foundation
import Testing
@testable import MarketingRenderer

/// Embedded ICC profiles are converted to sRGB. The profiles are built here (no system
/// files), so the tests run on Linux too. Expected values come from littleCMS with Apple's
/// "Display P3.icc", relative colorimetric intent.
@Suite struct ColorProfileTests {
    /// Test colors: (P3 value, expected sRGB value).
    static let p3Samples: [(p3: [UInt8], srgb: [Int])] = [
        ([180, 120, 60], [190, 117, 45]),
        ([60, 140, 200], [0, 142, 205]),
        ([128, 128, 128], [128, 128, 128]),
        ([255, 255, 255], [255, 255, 255]),
        ([0, 0, 0], [0, 0, 0]),
        ([230, 40, 60], [251, 0, 50]),
    ]

    /// One 8x8 block per sample color.
    static let samplesImage: RasterImage = {
        let block = 8
        var pixels = [UInt8](repeating: 255, count: p3Samples.count * block * block * 4)
        let width = p3Samples.count * block
        for y in 0..<block {
            for x in 0..<width {
                let color = p3Samples[x / block].p3
                let offset = (y * width + x) * 4
                pixels[offset] = color[0]; pixels[offset + 1] = color[1]; pixels[offset + 2] = color[2]
            }
        }
        return RasterImage(width: width, height: block, pixels: pixels)
    }()

    private func sampleColors(_ image: RasterImage) -> [[Int]] {
        (0..<Self.p3Samples.count).map { index in
            let offset = (4 * image.width + index * 8 + 4) * 4
            return (0..<3).map { Int(image.pixels[offset + $0]) }
        }
    }

    private func expectSamples(_ image: RasterImage, tolerance: Int) {
        for (actual, sample) in zip(sampleColors(image), Self.p3Samples) {
            #expect(zip(actual, sample.srgb).allSatisfy { abs($0 - $1) <= tolerance }, "P3 \(sample.p3) → \(actual), expected \(sample.srgb)")
        }
    }

    @Test func displayP3PNGIsConvertedToSRGB() throws {
        let png = try ICCTestFiles.png(Self.samplesImage, icc: ICCTestFiles.profile(ICCTestFiles.displayP3))
        expectSamples(try ImageCodec.decode(png, from: "p3.png"), tolerance: 1)
    }

    /// JPEG profiles can be split over several APP2 segments.
    @Test func displayP3JPEGInTwoSegmentsIsConverted() throws {
        let jpeg = try ICCTestFiles.jpeg(Self.samplesImage, icc: ICCTestFiles.profile(ICCTestFiles.displayP3), segments: 2)
        expectSamples(try ImageCodec.decode(jpeg, from: "p3.jpg"), tolerance: 3)
    }

    /// An sRGB profile, a broken profile or none at all: the pixels stay exactly as decoded.
    @Test(arguments: ["srgb", "truncated", "gray", "none"])
    func otherProfilesLeavePixelsUnchanged(_ kind: String) throws {
        let plain = try ImageCodec.decode(try ImageCodec.encodePNG(Self.samplesImage), from: "plain.png")
        var icc = ICCTestFiles.profile(ICCTestFiles.sRGB)
        switch kind {
        case "truncated": icc = icc.prefix(150)
        case "gray": icc.replaceSubrange(16..<20, with: Array("GRAY".utf8))
        default: break
        }
        let data = kind == "none" ? try ImageCodec.encodePNG(Self.samplesImage) : try ICCTestFiles.png(Self.samplesImage, icc: icc)
        #expect(try ImageCodec.decode(data, from: "\(kind).png").pixels == plain.pixels)
    }

    @Test func profileIsFoundInPNGAndJPEG() throws {
        let icc = ICCTestFiles.profile(ICCTestFiles.displayP3)
        #expect(ColorProfile.embeddedICC(in: try ICCTestFiles.png(Self.samplesImage, icc: icc)) == icc)
        #expect(ColorProfile.embeddedICC(in: try ICCTestFiles.jpeg(Self.samplesImage, icc: icc, segments: 3)) == icc)
        #expect(ColorProfile.embeddedICC(in: try ImageCodec.encodePNG(Self.samplesImage)) == nil)
        #expect(ColorProfile.conversion(for: ICCTestFiles.profile(ICCTestFiles.sRGB)) == nil)
    }
}

/// Builds minimal ICC profiles and PNG/JPEG files that embed them.
enum ICCTestFiles {
    /// Colorants (rXYZ, gXYZ, bXYZ) as s15Fixed16 values, D50-adapted.
    typealias Colorants = [[Int32]]
    /// From Apple's "Display P3.icc".
    static let displayP3: Colorants = [[33759, 15807, -69], [19135, 45367, 2745], [10296, 4363, 51385]]
    static let sRGB: Colorants = [[0.4360747, 0.2225045, 0.0139322], [0.3850649, 0.7168786, 0.0971045], [0.1430804, 0.0606169, 0.7141733]]
        .map { $0.map { Int32(($0 * 65536).rounded()) } }

    /// RGB matrix/TRC profile with the sRGB tone curve (as Display P3 uses).
    static func profile(_ colorants: Colorants) -> Data {
        var tagData = Data()
        var entries: [(String, Int, Int)] = []
        let tableEnd = 128 + 4 + 6 * 12
        for (name, xyz) in zip(["rXYZ", "gXYZ", "bXYZ"], colorants) {
            entries.append((name, tableEnd + tagData.count, 20))
            tagData.append(Data("XYZ ".utf8))
            tagData.append(Data(count: 4))
            for value in xyz { tagData.append(contentsOf: bigEndian(value)) }
        }
        let curveOffset = tableEnd + tagData.count
        // Parametric curve type 3 (the sRGB curve): g, a, b, c, d.
        let values: [Double] = [2.4, 1 / 1.055, 0.055 / 1.055, 1 / 12.92, 0.04045]
        let parameters: [Int32] = values.map { Int32(($0 * 65536).rounded()) }
        tagData.append(Data("para".utf8))
        tagData.append(Data(count: 4))
        tagData.append(contentsOf: bigEndian(UInt16(3)))
        tagData.append(Data(count: 2))
        for parameter in parameters { tagData.append(contentsOf: bigEndian(parameter)) }
        for name in ["rTRC", "gTRC", "bTRC"] { entries.append((name, curveOffset, 32)) }

        var header = Data(count: 128)
        let size = tableEnd + tagData.count
        header.replaceSubrange(0..<4, with: bigEndian(UInt32(size)))
        header.replaceSubrange(16..<20, with: Array("RGB ".utf8))
        header.replaceSubrange(20..<24, with: Array("XYZ ".utf8))
        header.replaceSubrange(36..<40, with: Array("acsp".utf8))
        var table = bigEndian(UInt32(entries.count))
        for (name, offset, length) in entries {
            table += Array(name.utf8) + bigEndian(UInt32(offset)) + bigEndian(UInt32(length))
        }
        return header + Data(table) + tagData
    }

    /// PNG with an `iCCP` chunk right after IHDR.
    static func png(_ image: RasterImage, icc: Data) throws -> Data {
        let png = try ImageCodec.encodePNG(image)
        var chunkData = Data("Test profile".utf8)
        chunkData.append(contentsOf: [0, 0]) // name terminator, compression method 0 (zlib)
        chunkData.append(zlibStored(icc))
        var typeAndData = Data("iCCP".utf8)
        typeAndData.append(chunkData)
        var chunk = Data(bigEndian(UInt32(chunkData.count)))
        chunk.append(typeAndData)
        chunk.append(contentsOf: bigEndian(crc32(typeAndData)))
        let afterIHDR = 8 + 4 + 4 + 13 + 4
        var result = Data(png.prefix(afterIHDR))
        result.append(chunk)
        result.append(png.dropFirst(afterIHDR))
        return result
    }

    /// Best-quality JPEG with the profile in `segments` APP2 segments right after SOI.
    static func jpeg(_ image: RasterImage, icc: Data, segments: Int) throws -> Data {
        let jpeg = try ImageCodec.encodeJPEG(image, quality: 1)
        let partSize = (icc.count + segments - 1) / segments
        var markers = Data()
        for index in 0..<segments {
            let part = icc.dropFirst(index * partSize).prefix(partSize)
            markers += [0xFF, 0xE2] + bigEndian(UInt16(2 + 14 + part.count))
            markers += Data("ICC_PROFILE".utf8) + [0, UInt8(index + 1), UInt8(segments)] + part
        }
        return jpeg.prefix(2) + markers + jpeg.dropFirst(2)
    }

    /// zlib stream with one uncompressed (stored) deflate block.
    private static func zlibStored(_ data: Data) -> Data {
        var result = Data([0x78, 0x01, 0x01])
        let length = UInt16(data.count)
        result += [UInt8(length & 0xFF), UInt8(length >> 8), UInt8(~length & 0xFF), UInt8(~length >> 8)]
        result += data
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in data { a = (a + UInt32(byte)) % 65521; b = (b + a) % 65521 }
        return result + bigEndian(b << 16 | a)
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 }
        }
        return ~crc
    }

    private static func bigEndian<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
        withUnsafeBytes(of: value.bigEndian) { Array($0) }
    }
}
