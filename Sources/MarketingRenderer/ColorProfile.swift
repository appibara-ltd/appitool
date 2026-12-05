import CStb
#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// Converts images with an embedded ICC color profile (e.g. Display P3 screenshots from
/// iPhones and Macs) to sRGB, the color space the canvas and the JPEG output use.
///
/// Supported: RGB "matrix/TRC" profiles, which covers Display P3, Adobe RGB, ProPhoto,
/// Rec. 709/2020 and typical monitor profiles. Images without a profile, with an sRGB
/// profile, or with a profile type that isn't supported (LUT-based, gray, CMYK) are left as
/// they are. The conversion is relative colorimetric: colors outside sRGB are clipped,
/// as CoreGraphics does by default.
struct ColorProfile {
    /// Linear-light 3x3 matrix from the image's RGB to sRGB (row-major).
    let matrix: [Float]
    /// Per channel (r, g, b): 8-bit value → linear light.
    let decode: [[Float]]

    // MARK: - Finding the profile

    /// The ICC profile embedded in PNG (`iCCP` chunk) or JPEG (`APP2 ICC_PROFILE` segments) data.
    static func embeddedICC(in data: Data) -> Data? {
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Data? in
            let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
            if bytes.count > 8 && bytes.prefix(8).elementsEqual(pngSignature) { return pngICC(bytes) }
            if bytes.count > 4 && bytes[0] == 0xFF && bytes[1] == 0xD8 { return jpegICC(bytes) }
            return nil
        }
    }

    private static func pngICC(_ bytes: UnsafeRawBufferPointer) -> Data? {
        var offset = 8
        while offset + 12 <= bytes.count {
            let length = Int(readUInt32(bytes, offset))
            let type = String(decoding: bytes[(offset + 4)..<(offset + 8)], as: UTF8.self)
            let start = offset + 8, end = start + length
            guard length >= 0, end + 4 <= bytes.count else { return nil }
            switch type {
            case "iCCP":
                // Profile name (1-79 bytes, NUL-terminated), compression method (0 = zlib), zlib data.
                guard let nul = bytes[start..<end].firstIndex(of: 0), nul + 2 <= end, bytes[nul + 1] == 0 else { return nil }
                return inflate(UnsafeRawBufferPointer(rebasing: bytes[(nul + 2)..<end]))
            case "sRGB", "IDAT", "IEND":
                return nil // explicitly sRGB, or past the place where a profile may appear
            default:
                offset = end + 4 // skip the CRC
            }
        }
        return nil
    }

    private static func jpegICC(_ bytes: UnsafeRawBufferPointer) -> Data? {
        var parts: [Int: Data] = [:]
        var expected = 0
        var offset = 2
        let tag = Array("ICC_PROFILE\0".utf8)
        while offset + 4 <= bytes.count {
            guard bytes[offset] == 0xFF else { return nil }
            let marker = bytes[offset + 1]
            if marker == 0xFF { offset += 1; continue } // fill byte
            if marker == 0xD8 || marker == 0x01 || (0xD0...0xD7).contains(marker) { offset += 2; continue }
            if marker == 0xDA || marker == 0xD9 { break } // image data starts: no more metadata
            let length = Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
            let start = offset + 4, end = offset + 2 + length
            guard length >= 2, end <= bytes.count else { return nil }
            if marker == 0xE2, end - start > 14, bytes[start..<(start + 12)].elementsEqual(tag) {
                let sequence = Int(bytes[start + 12]), count = Int(bytes[start + 13])
                expected = count
                parts[sequence] = Data(bytes[(start + 14)..<end])
            }
            offset = end
        }
        guard expected > 0, parts.count == expected else { return nil }
        var profile = Data()
        for sequence in 1...expected {
            guard let part = parts[sequence] else { return nil }
            profile.append(part)
        }
        return profile
    }

    private static func inflate(_ compressed: UnsafeRawBufferPointer) -> Data? {
        guard let base = compressed.baseAddress, compressed.count > 0, compressed.count < Int(Int32.max) else { return nil }
        var length: Int32 = 0
        guard let output = stbi_zlib_decode_malloc(base.assumingMemoryBound(to: CChar.self), Int32(compressed.count), &length) else {
            return nil
        }
        defer { stbi_image_free(output) }
        return Data(bytes: output, count: Int(length))
    }

    // MARK: - Reading the profile

    /// The conversion to sRGB for an ICC profile; nil if the profile is sRGB (nothing to do)
    /// or not a supported RGB matrix/TRC profile.
    static func conversion(for icc: Data) -> ColorProfile? {
        icc.withUnsafeBytes { bytes -> ColorProfile? in
            guard bytes.count >= 132,
                  String(decoding: bytes[16..<20], as: UTF8.self) == "RGB ",
                  String(decoding: bytes[20..<24], as: UTF8.self) == "XYZ "
            else { return nil }
            var tags: [String: (offset: Int, size: Int)] = [:]
            let count = Int(readUInt32(bytes, 128))
            guard count < 1000, 132 + count * 12 <= bytes.count else { return nil }
            for index in 0..<count {
                let entry = 132 + index * 12
                let offset = Int(readUInt32(bytes, entry + 4)), size = Int(readUInt32(bytes, entry + 8))
                guard offset + size <= bytes.count else { continue }
                tags[String(decoding: bytes[entry..<(entry + 4)], as: UTF8.self)] = (offset, size)
            }
            func xyz(_ name: String) -> [Double]? {
                guard let tag = tags[name], tag.size >= 20,
                      String(decoding: bytes[tag.offset..<(tag.offset + 4)], as: UTF8.self) == "XYZ "
                else { return nil }
                return (0..<3).map { readS15Fixed16(bytes, tag.offset + 8 + $0 * 4) }
            }
            guard let red = xyz("rXYZ"), let green = xyz("gXYZ"), let blue = xyz("bXYZ"),
                  let redCurve = curve(bytes, tags["rTRC"]),
                  let greenCurve = curve(bytes, tags["gTRC"]),
                  let blueCurve = curve(bytes, tags["bTRC"])
            else { return nil }

            // Image RGB → XYZ (D50, as ICC colorants are) → linear sRGB.
            let toXYZ = [red[0], green[0], blue[0], red[1], green[1], blue[1], red[2], green[2], blue[2]]
            guard let fromXYZ = invert(sRGBToXYZ) else { return nil }
            let matrix = multiply(fromXYZ, toXYZ)
            let curves = [redCurve, greenCurve, blueCurve]
            let decode = curves.map { curve in (0...255).map { Float(curve(Double($0) / 255)) } }

            // Close enough to sRGB already: keep the pixels exactly as they are.
            let identity = [1.0, 0, 0, 0, 1, 0, 0, 0, 1]
            let matrixIsIdentity = zip(matrix, identity).allSatisfy { abs($0 - $1) < 0.002 }
            let curvesAreSRGB = decode.allSatisfy { table in
                (0...255).allSatisfy { abs(Double(table[$0]) - sRGBToLinear(Double($0) / 255)) < 0.001 }
            }
            if matrixIsIdentity && curvesAreSRGB { return nil }
            return ColorProfile(matrix: matrix.map(Float.init), decode: decode)
        }
    }

    /// A tone curve tag (`curv` or `para`) as a function on 0...1.
    private static func curve(_ bytes: UnsafeRawBufferPointer, _ tag: (offset: Int, size: Int)?) -> ((Double) -> Double)? {
        guard let tag, tag.size >= 12 else { return nil }
        let type = String(decoding: bytes[tag.offset..<(tag.offset + 4)], as: UTF8.self)
        switch type {
        case "curv":
            let count = Int(readUInt32(bytes, tag.offset + 8))
            guard tag.size >= 12 + count * 2 else { return nil }
            if count == 0 { return { $0 } }
            if count == 1 {
                let gamma = Double(readUInt16(bytes, tag.offset + 12)) / 256
                return { pow($0, gamma) }
            }
            let table = (0..<count).map { Double(readUInt16(bytes, tag.offset + 12 + $0 * 2)) / 65535 }
            return { x in
                let position = min(1, max(0, x)) * Double(count - 1)
                let index = min(count - 2, Int(position))
                let fraction = position - Double(index)
                return table[index] * (1 - fraction) + table[index + 1] * fraction
            }
        case "para":
            let function = Int(readUInt16(bytes, tag.offset + 8))
            let parameterCounts = [1, 3, 4, 5, 7]
            guard function < parameterCounts.count, tag.size >= 12 + parameterCounts[function] * 4 else { return nil }
            let p = (0..<parameterCounts[function]).map { readS15Fixed16(bytes, tag.offset + 12 + $0 * 4) }
            let g = p[0]
            switch function {
            case 0: return { pow($0, g) }
            case 1: return { x in x >= -p[2] / p[1] ? pow(p[1] * x + p[2], g) : 0 }
            case 2: return { x in x >= -p[2] / p[1] ? pow(p[1] * x + p[2], g) + p[3] : p[3] }
            case 3: return { x in x >= p[4] ? pow(p[1] * x + p[2], g) : p[3] * x }
            default: return { x in x >= p[4] ? pow(p[1] * x + p[2], g) + p[5] : p[3] * x + p[6] }
            }
        default:
            return nil
        }
    }

    // MARK: - Converting pixels

    /// Converts straight (not premultiplied) RGBA pixels in place; alpha is kept.
    func apply(to pixels: UnsafeMutablePointer<UInt8>, count: Int) {
        let m = matrix
        let (r, g, b) = (decode[0], decode[1], decode[2])
        let encode = Self.encodeTable
        let scale = Float(Self.encodeTable.count - 1)
        r.withUnsafeBufferPointer { r in
            g.withUnsafeBufferPointer { g in
                b.withUnsafeBufferPointer { b in
                    encode.withUnsafeBufferPointer { encode in
                        for index in stride(from: 0, to: count, by: 4) {
                            let lr = r[Int(pixels[index])], lg = g[Int(pixels[index + 1])], lb = b[Int(pixels[index + 2])]
                            let outputs = (
                                m[0] * lr + m[1] * lg + m[2] * lb,
                                m[3] * lr + m[4] * lg + m[5] * lb,
                                m[6] * lr + m[7] * lg + m[8] * lb
                            )
                            pixels[index] = encode[Int(min(1, max(0, outputs.0)) * scale + 0.5)]
                            pixels[index + 1] = encode[Int(min(1, max(0, outputs.1)) * scale + 0.5)]
                            pixels[index + 2] = encode[Int(min(1, max(0, outputs.2)) * scale + 0.5)]
                        }
                    }
                }
            }
        }
    }

    /// Linear light (0...1 in 16384 steps) → 8-bit sRGB. Fine enough steps for deep shadows,
    /// where the sRGB curve is steepest.
    private static let encodeTable: [UInt8] = (0..<16384).map { step in
        let linear = Double(step) / 16383
        let encoded = linear <= 0.0031308 ? linear * 12.92 : 1.055 * pow(linear, 1 / 2.4) - 0.055
        return UInt8(max(0, min(255, (encoded * 255).rounded())))
    }

    private static func sRGBToLinear(_ value: Double) -> Double {
        value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    /// sRGB primaries adapted to D50 (Bradford), the reference white of ICC colorants.
    private static let sRGBToXYZ: [Double] = [
        0.4360747, 0.3850649, 0.1430804,
        0.2225045, 0.7168786, 0.0606169,
        0.0139322, 0.0971045, 0.7141733,
    ]
}

// MARK: - Small helpers

private func readUInt32(_ bytes: UnsafeRawBufferPointer, _ offset: Int) -> UInt32 {
    UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16 | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
}

private func readUInt16(_ bytes: UnsafeRawBufferPointer, _ offset: Int) -> UInt16 {
    UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
}

private func readS15Fixed16(_ bytes: UnsafeRawBufferPointer, _ offset: Int) -> Double {
    Double(Int32(bitPattern: readUInt32(bytes, offset))) / 65536
}

private func multiply(_ a: [Double], _ b: [Double]) -> [Double] {
    (0..<9).map { index in
        let row = index / 3, column = index % 3
        return (0..<3).reduce(0) { $0 + a[row * 3 + $1] * b[$1 * 3 + column] }
    }
}

private func invert(_ m: [Double]) -> [Double]? {
    let determinant = m[0] * (m[4] * m[8] - m[5] * m[7]) - m[1] * (m[3] * m[8] - m[5] * m[6]) + m[2] * (m[3] * m[7] - m[4] * m[6])
    guard abs(determinant) > 1e-12 else { return nil }
    let adjugate = [
        m[4] * m[8] - m[5] * m[7], m[2] * m[7] - m[1] * m[8], m[1] * m[5] - m[2] * m[4],
        m[5] * m[6] - m[3] * m[8], m[0] * m[8] - m[2] * m[6], m[2] * m[3] - m[0] * m[5],
        m[3] * m[7] - m[4] * m[6], m[1] * m[6] - m[0] * m[7], m[0] * m[4] - m[1] * m[3],
    ]
    return adjugate.map { $0 / determinant }
}
