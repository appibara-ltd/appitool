#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// Gaussian blur approximated by three box blurs per axis: each pass costs the same for
/// any radius, and three passes are visually indistinguishable from a true Gaussian.
enum ShadowBlur {
    /// Blurs `values` (rows from the top, `width` × `height`) in place. Values past the
    /// edges count as 0, so leave room around the shape (3 σ) to keep it from being clipped.
    static func gaussian(_ values: inout [Float], width: Int, height: Int, sigma: Double) {
        guard sigma >= 0.5, width > 0, height > 0, values.count == width * height else { return }
        var scratch = [Float](repeating: 0, count: values.count)
        for size in boxSizes(sigma: sigma) {
            let radius = (size - 1) / 2
            guard radius > 0 else { continue }
            if columnsInRowOrder {
                horizontalBoxPass(from: values, into: &scratch, width: width, height: height, radius: radius)
                verticalBoxPass(from: scratch, into: &values, width: width, height: height, radius: radius)
            } else {
                boxPass(from: values, into: &scratch, count: height, length: width, stride: 1, lineStride: width, radius: radius)
                boxPass(from: scratch, into: &values, count: width, length: height, stride: width, lineStride: 1, radius: radius)
            }
        }
    }

    /// Runs the vertical pass row by row (all columns at once) instead of column by column,
    /// which reads memory in order, and the horizontal one eight rows at a time. Each line gets
    /// exactly the same additions in the same order, so the result is identical; off only to
    /// compare against `boxPass` in tests.
    @TaskLocal static var columnsInRowOrder = true

    /// `boxPass` along every row of a `width` x `height` grid, eight rows at a time.
    private static func horizontalBoxPass(from source: [Float], into target: inout [Float], width: Int, height: Int, radius: Int) {
        let together = height / 8 * 8
        let scale = 1 / Float(2 * radius + 1)
        source.withUnsafeBufferPointer { src in
            target.withUnsafeMutableBufferPointer { dst in
                @inline(__always) func column(_ base: Int, _ x: Int) -> SIMD8<Float> {
                    let at = base + x
                    return SIMD8(src[at], src[at + width], src[at + 2 * width], src[at + 3 * width],
                                 src[at + 4 * width], src[at + 5 * width], src[at + 6 * width], src[at + 7 * width])
                }
                for row in stride(from: 0, to: together, by: 8) {
                    let base = row * width
                    var sum = SIMD8<Float>()
                    for x in 0..<min(radius, width) { sum += column(base, x) }
                    for x in 0..<width {
                        if x + radius < width { sum += column(base, x + radius) }
                        if x - radius - 1 >= 0 { sum -= column(base, x - radius - 1) }
                        let value = sum * scale
                        for line in 0..<8 { dst[base + line * width + x] = max(0, value[line]) }
                    }
                }
            }
        }
        if together < height {
            boxPass(from: source, into: &target, count: height - together, length: width, stride: 1, lineStride: width, radius: radius, first: together)
        }
    }

    /// `boxPass` down every column of a `width` x `height` grid, one row at a time.
    private static func verticalBoxPass(from source: [Float], into target: inout [Float], width: Int, height: Int, radius: Int) {
        let scale = 1 / Float(2 * radius + 1)
        var sums = [Float](repeating: 0, count: width)
        source.withUnsafeBufferPointer { src in
            target.withUnsafeMutableBufferPointer { dst in
                sums.withUnsafeMutableBufferPointer { sums in
                    for i in 0..<min(radius, height) {
                        let row = i * width
                        for column in 0..<width { sums[column] += src[row + column] }
                    }
                    for i in 0..<height {
                        let entering = i + radius, leaving = i - radius - 1
                        if entering < height {
                            let row = entering * width
                            for column in 0..<width { sums[column] += src[row + column] }
                        }
                        if leaving >= 0 {
                            let row = leaving * width
                            for column in 0..<width { sums[column] -= src[row + column] }
                        }
                        let row = i * width
                        for column in 0..<width { dst[row + column] = max(0, sums[column] * scale) }
                    }
                }
            }
        }
    }

    /// Widths (odd) of the three boxes whose sequence has the Gaussian's variance
    /// (W. Jarosz, "Fast Image Convolutions"; I. Kovesi, "Fast Almost-Gaussian Filtering").
    static func boxSizes(sigma: Double, passes: Int = 3) -> [Int] {
        let n = Double(passes)
        let ideal = (12 * sigma * sigma / n + 1).squareRoot()
        var lower = Int(ideal.rounded(.down))
        if lower % 2 == 0 { lower -= 1 }
        lower = max(1, lower)
        let upper = lower + 2
        let wl = Double(lower)
        let lowerCount = Int(((12 * sigma * sigma - n * wl * wl - 4 * n * wl - 3 * n) / (-4 * wl - 4)).rounded())
        return (0..<passes).map { $0 < lowerCount ? lower : upper }
    }

    /// One box blur along `count` lines of `length` samples (`stride` apart; lines `lineStride` apart).
    private static func boxPass(
        from source: [Float], into target: inout [Float], count: Int, length: Int, stride: Int, lineStride: Int, radius: Int, first: Int = 0
    ) {
        let scale = 1 / Float(2 * radius + 1)
        source.withUnsafeBufferPointer { src in
            target.withUnsafeMutableBufferPointer { dst in
                for line in first..<(first + count) {
                    let base = line * lineStride
                    var sum: Float = 0
                    // Window [i - radius, i + radius], samples outside the line are 0.
                    for i in 0..<min(radius, length) { sum += src[base + i * stride] }
                    for i in 0..<length {
                        let entering = i + radius, leaving = i - radius - 1
                        if entering < length { sum += src[base + entering * stride] }
                        if leaving >= 0 { sum -= src[base + leaving * stride] }
                        dst[base + i * stride] = max(0, sum * scale)
                    }
                }
            }
        }
    }
}

extension Canvas {
    /// The canvas's alpha (0...1) with `padding` empty pixels on every side, as coverage at
    /// origin (-padding, -padding).
    func alphaCoverage(padding: Int) -> Coverage {
        let paddedWidth = width + 2 * padding, paddedHeight = height + 2 * padding
        var values = [Float](repeating: 0, count: paddedWidth * paddedHeight)
        pixels.withUnsafeBufferPointer { src in
            values.withUnsafeMutableBufferPointer { dst in
                for y in 0..<height {
                    let row = (y + padding) * paddedWidth + padding
                    for x in 0..<width {
                        let alpha = src[(y * width + x) * 4 + 3]
                        if alpha != 0 { dst[row + x] = Float(alpha) / 255 }
                    }
                }
            }
        }
        return Coverage(originX: -padding, originY: -padding, width: paddedWidth, height: paddedHeight, values: values)
    }
}

extension AlphaMask {
    /// An antialiased rounded rectangle filling a mask of `width` × `height` pixels (rounded
    /// up); nil for an empty size. `radius` is clamped to half the shorter side.
    static func roundedRect(width: Double, height: Double, radius: Double) -> AlphaMask? {
        let w = Int(width.rounded(.up)), h = Int(height.rounded(.up))
        let size = w.multipliedReportingOverflow(by: h)
        guard w > 0, h > 0, !size.overflow, size.partialValue <= RenderLimits.maxLayerPixels else { return nil }
        let r = max(0, min(radius, width / 2, height / 2))
        var values = [UInt8](repeating: 255, count: size.partialValue)
        let corner = Int(r.rounded(.up))
        guard corner > 0 else { return AlphaMask(width: w, height: h, values: values) }
        // Only the four corner squares differ from 255: coverage from the distance to the arc.
        for y in 0..<min(h, corner + 1) {
            for x in 0..<min(w, corner + 1) {
                let dx = r - (Double(x) + 0.5), dy = r - (Double(y) + 0.5)
                guard dx > 0, dy > 0 else { continue }
                let coverage = max(0, min(1, r - (dx * dx + dy * dy).squareRoot() + 0.5))
                let value = UInt8((coverage * 255).rounded())
                // Mirror into all four corners (x/y counted from each corner's edges).
                for (px, py) in [(x, y), (w - 1 - x, y), (x, h - 1 - y), (w - 1 - x, h - 1 - y)] where px >= 0 && py >= 0 && px < w && py < h {
                    values[py * w + px] = min(values[py * w + px], value)
                }
            }
        }
        return AlphaMask(width: w, height: h, values: values)
    }
}
