#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// A validated `bg_gradient`, ready to draw: stops parsed and premultiplied.
struct GradientFill {
    /// Most stops a gradient may have.
    static let maxStops = 64

    let kind: BackgroundGradient.Kind
    let angle: Double
    let center: (x: Double, y: Double)
    let radius: Double
    let layer: BackgroundGradient.Layer
    /// Positions (ascending) and premultiplied colors (0...1) with the gradient opacity applied.
    let stops: [(position: Double, color: (r: Double, g: Double, b: Double, a: Double))]

    /// Nil when the gradient has no stops (none is drawn).
    init?(_ gradient: BackgroundGradient) throws {
        guard !gradient.stops.isEmpty else { return nil }
        func invalid(_ message: String) -> MarketingRenderError { .invalidContent("bg_gradient.\(message)") }
        guard gradient.stops.count >= 2 else { throw invalid("stops needs at least 2 stops, got 1") }
        guard gradient.stops.count <= Self.maxStops else {
            throw invalid("stops has \(gradient.stops.count) stops, at most \(Self.maxStops) are allowed")
        }
        guard (0...1).contains(gradient.opacity) else { throw invalid("opacity must be between 0 and 1, got \(gradient.opacity)") }
        guard gradient.angle.isFinite, (-360...360).contains(gradient.angle) else {
            throw invalid("angle must be between -360 and 360, got \(gradient.angle)")
        }
        guard gradient.centerX.isFinite, gradient.centerY.isFinite, (-10...10).contains(gradient.centerX), (-10...10).contains(gradient.centerY) else {
            throw invalid("center_x and center_y must be between -10 and 10")
        }
        guard gradient.radius.isFinite, gradient.radius > 0, gradient.radius <= 10 else {
            throw invalid("radius must be greater than 0 and at most 10, got \(gradient.radius)")
        }
        var stops: [(position: Double, color: (r: Double, g: Double, b: Double, a: Double))] = []
        for (index, stop) in gradient.stops.enumerated() {
            let color: RGBColor
            do { color = try RGBColor(hex: stop.color) } catch {
                throw invalid("stops[\(index)].color must be #RRGGBB or #RGB, got \"\(stop.color)\"")
            }
            guard (0...1).contains(stop.position) else {
                throw invalid("stops[\(index)].position must be between 0 and 1, got \(stop.position)")
            }
            if let previous = stops.last, stop.position < previous.position {
                throw invalid("stops[\(index)].position must not be smaller than the previous stop's (\(previous.position))")
            }
            guard (0...1).contains(stop.opacity) else {
                throw invalid("stops[\(index)].opacity must be between 0 and 1, got \(stop.opacity)")
            }
            let alpha = stop.opacity * gradient.opacity
            stops.append((stop.position, (color.red * alpha, color.green * alpha, color.blue * alpha, alpha)))
        }
        kind = gradient.type
        angle = gradient.angle
        center = (gradient.centerX, gradient.centerY)
        radius = gradient.radius
        layer = gradient.layer
        self.stops = stops
    }

    /// Every stop (and the gradient) is fully opaque, so the gradient replaces whatever is
    /// under it: an opaque pixel's result doesn't depend on the canvas.
    var isOpaque: Bool { stops.allSatisfy { $0.color.a == 1 } }

    /// Shortcuts that give the same pixels (an opaque pixel isn't blended); off only to
    /// compare against the plain path in tests.
    @TaskLocal static var opaqueShortcuts = true

    /// Entries of the color lookup table over t = 0...1.
    private static let tableSize = 4096

    /// Premultiplied colors (0...255) sampled along the gradient; before the first and
    /// after the last stop the end colors continue, as in CSS.
    private func colorTable() -> [Float] {
        var table = [Float](repeating: 0, count: Self.tableSize * 4)
        var segment = 0
        for entry in 0..<Self.tableSize {
            let t = Double(entry) / Double(Self.tableSize - 1)
            while segment < stops.count - 1 && stops[segment + 1].position < t { segment += 1 }
            let color: (r: Double, g: Double, b: Double, a: Double)
            if t <= stops[0].position {
                color = stops[0].color
            } else if segment >= stops.count - 1 {
                color = stops[stops.count - 1].color
            } else {
                let from = stops[segment], to = stops[segment + 1]
                let span = to.position - from.position
                let f = span > 0 ? (t - from.position) / span : 1
                color = (
                    from.color.r + (to.color.r - from.color.r) * f, from.color.g + (to.color.g - from.color.g) * f,
                    from.color.b + (to.color.b - from.color.b) * f, from.color.a + (to.color.a - from.color.a) * f
                )
            }
            table[entry * 4] = Float(color.r * 255)
            table[entry * 4 + 1] = Float(color.g * 255)
            table[entry * 4 + 2] = Float(color.b * 255)
            table[entry * 4 + 3] = Float(color.a)
        }
        return table
    }

    /// 4x4 ordered-dither offsets in 0...255 units (about ±0.47), so 8-bit output and JPEG
    /// don't turn slow gradients into visible bands.
    private static let dither: [Float] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5].map { (Float($0) + 0.5) / 16 - 0.5 }

    /// Draws the gradient over everything on the canvas (premultiplied source-over).
    func draw(on canvas: Canvas) {
        let width = Double(canvas.width), height = Double(canvas.height)
        // t at pixel center (x, y) = tx * x + ty * y + t0 (linear), or distance / radius (radial).
        let radians = angle * .pi / 180
        let direction = (x: sin(radians), y: -cos(radians))
        // CSS gradient line: through the center, long enough that the corners get t 0 and 1.
        let length = abs(width * direction.x) + abs(height * direction.y)
        let tx = direction.x / length, ty = direction.y / length
        let t0 = 0.5 - (width / 2 * direction.x + height / 2 * direction.y) / length
        let centerX = center.x * width, centerY = center.y * height
        let radiusPixels = radius * (width * width + height * height).squareRoot()
        let table = colorTable()
        let last = Float(Self.tableSize - 1)
        let linear = kind == .linear
        let shortcuts = Self.opaqueShortcuts

        canvas.pixels.withUnsafeMutableBufferPointer { pixels in
            table.withUnsafeBufferPointer { table in
                for y in 0..<canvas.height {
                    let py = Double(y) + 0.5
                    let rowStart = y * canvas.width * 4
                    for x in 0..<canvas.width {
                        let px = Double(x) + 0.5
                        let t: Double
                        if linear {
                            t = tx * px + ty * py + t0
                        } else {
                            let dx = px - centerX, dy = py - centerY
                            t = (dx * dx + dy * dy).squareRoot() / radiusPixels
                        }
                        let entry = Int(Float(min(1, max(0, t))) * last + 0.5) * 4
                        let alpha = table[entry + 3]
                        guard alpha > 0 else { continue }
                        let offset = Self.dither[(y & 3) * 4 + (x & 3)]
                        let index = rowStart + x * 4
                        if shortcuts && alpha == 1 {
                            // keep = 0: the canvas pixel times 0 adds exactly 0 below.
                            for channel in 0..<3 {
                                pixels[index + channel] = UInt8(min(255, max(0, table[entry + channel] + offset + 0.5)))
                            }
                            pixels[index + 3] = 255
                            continue
                        }
                        let keep = 1 - alpha
                        for channel in 0..<3 {
                            let value = table[entry + channel] + Float(pixels[index + channel]) * keep + offset
                            pixels[index + channel] = UInt8(min(255, max(0, value + 0.5)))
                        }
                        pixels[index + 3] = UInt8(min(255, alpha * 255 + Float(pixels[index + 3]) * keep + 0.5))
                    }
                }
            }
        }
    }
}
