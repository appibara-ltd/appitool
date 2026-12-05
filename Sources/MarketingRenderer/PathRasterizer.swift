#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// Collects outlines (in canvas pixels, y down) and rasterizes them into antialiased
/// coverage with the nonzero-style accumulation method (signed area per pixel, then a
/// running sum per row, clamped to 1). Overlapping contours, common in variable fonts,
/// therefore stay solid.
struct PathRasterizer {
    private var segments: [(x0: Double, y0: Double, x1: Double, y1: Double)] = []
    private var start = (x: 0.0, y: 0.0)
    private var current = (x: 0.0, y: 0.0)
    private var open = false

    /// Curves are flattened until the chord is at most this far from the curve (pixels).
    private static let tolerance = 0.2

    var isEmpty: Bool { segments.isEmpty }

    mutating func move(to x: Double, _ y: Double) {
        close()
        start = (x, y)
        current = (x, y)
        open = true
    }

    mutating func line(to x: Double, _ y: Double) {
        if current.x != x || current.y != y { segments.append((current.x, current.y, x, y)) }
        current = (x, y)
    }

    mutating func quad(_ cx: Double, _ cy: Double, to x: Double, _ y: Double) {
        let (x0, y0) = current
        let deviation = hypot(x0 - 2 * cx + x, y0 - 2 * cy + y) / 4
        let steps = max(1, min(64, Int((deviation / Self.tolerance).squareRoot().rounded(.up))))
        for step in 1...steps {
            let t = Double(step) / Double(steps), u = 1 - t
            line(to: u * u * x0 + 2 * u * t * cx + t * t * x, u * u * y0 + 2 * u * t * cy + t * t * y)
        }
    }

    mutating func cubic(_ c1x: Double, _ c1y: Double, _ c2x: Double, _ c2y: Double, to x: Double, _ y: Double) {
        let (x0, y0) = current
        let deviation = max(hypot(x0 - 2 * c1x + c2x, y0 - 2 * c1y + c2y), hypot(c1x - 2 * c2x + x, c1y - 2 * c2y + y)) * 0.75
        let steps = max(1, min(96, Int((deviation / Self.tolerance).squareRoot().rounded(.up))))
        for step in 1...steps {
            let t = Double(step) / Double(steps), u = 1 - t
            let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
            line(to: a * x0 + b * c1x + c * c2x + d * x, a * y0 + b * c1y + c * c2y + d * y)
        }
    }

    mutating func close() {
        if open { line(to: start.x, start.y) }
        open = false
    }

    /// Coverage of everything added so far; nil if nothing was drawn.
    mutating func rasterize() -> Coverage? {
        close()
        guard !segments.isEmpty else { return nil }
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        for segment in segments {
            minX = min(minX, segment.x0, segment.x1); maxX = max(maxX, segment.x0, segment.x1)
            minY = min(minY, segment.y0, segment.y1); maxY = max(maxY, segment.y0, segment.y1)
        }
        guard minX.isFinite, maxX.isFinite, minY.isFinite, maxY.isFinite else { return nil }
        let originX = Int(floor(minX)) - 1, originY = Int(floor(minY)) - 1
        let width = Int(ceil(maxX)) - originX + 2, height = Int(ceil(maxY)) - originY + 1
        guard width > 0, height > 0, width * height < 64_000_000 else { return nil }

        // One spare column per row for the right edge of the accumulation.
        let stride = width + 2
        var area = [Float](repeating: 0, count: stride * height)
        area.withUnsafeMutableBufferPointer { buffer in
            for segment in segments {
                Self.accumulate(
                    buffer, stride: stride, height: height,
                    segment.x0 - Double(originX), segment.y0 - Double(originY),
                    segment.x1 - Double(originX), segment.y1 - Double(originY)
                )
            }
        }
        var values = [Float](repeating: 0, count: width * height)
        area.withUnsafeBufferPointer { source in
            values.withUnsafeMutableBufferPointer { target in
                for row in 0..<height {
                    var sum: Float = 0
                    for column in 0..<width {
                        sum += source[row * stride + column]
                        target[row * width + column] = min(1, abs(sum))
                    }
                }
            }
        }
        return Coverage(originX: originX, originY: originY, width: width, height: height, values: values)
    }

    /// Adds the signed area of one line segment (font-rs accumulation algorithm).
    private static func accumulate(
        _ a: UnsafeMutableBufferPointer<Float>, stride: Int, height: Int,
        _ ax: Double, _ ay: Double, _ bx: Double, _ by: Double
    ) {
        guard ay != by else { return }
        let direction: Float = ay < by ? 1 : -1
        let (p0x, p0y, p1x, p1y) = ay < by ? (ax, ay, bx, by) : (bx, by, ax, ay)
        let dxdy = (p1x - p0x) / (p1y - p0y)
        var x = p0x
        let yStart = max(0, Int(floor(p0y)))
        if p0y < 0 { x -= p0y * dxdy }
        let yEnd = min(height, Int(ceil(p1y)))
        guard yStart < yEnd else { return }
        for y in yStart..<yEnd {
            let line = y * stride
            let dy = min(Double(y + 1), p1y) - max(Double(y), p0y)
            let xNext = x + dxdy * dy
            let d = Float(dy) * direction
            let (x0, x1) = x < xNext ? (x, xNext) : (xNext, x)
            let x0Floor = floor(x0)
            let x0i = max(0, Int(x0Floor))
            let x1Ceil = ceil(x1)
            let x1i = min(stride - 1, Int(x1Ceil))
            if x1i <= x0i + 1 {
                let xmf = Float(0.5 * (x + xNext) - x0Floor)
                a[line + x0i] += d - d * xmf
                if x0i + 1 < stride { a[line + x0i + 1] += d * xmf }
            } else {
                let s = Float(1 / (x1 - x0))
                let x0f = Float(x0 - x0Floor)
                let a0 = 0.5 * s * (1 - x0f) * (1 - x0f)
                let x1f = Float(x1 - x1Ceil + 1)
                let am = 0.5 * s * x1f * x1f
                a[line + x0i] += d * a0
                if x1i == x0i + 2 {
                    a[line + x0i + 1] += d * (1 - a0 - am)
                } else {
                    let a1 = s * (1.5 - x0f)
                    a[line + x0i + 1] += d * (a1 - a0)
                    if x0i + 2 < x1i - 1 {
                        for xi in (x0i + 2)..<(x1i - 1) { a[line + xi] += d * s }
                    }
                    let a2 = a1 + Float(x1i - x0i - 3) * s
                    a[line + x1i - 1] += d * (1 - a2 - am)
                }
                a[line + x1i] += d * am
            }
            x = xNext
        }
    }
}
