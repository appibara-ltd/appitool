import CHarfBuzz
#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// Draws color glyphs (emoji) with HarfBuzz's paint API on our own raster engine.
///
/// HarfBuzz walks the glyph's color description and calls back with simple operations:
/// transforms, clips, solid and gradient fills, PNG images and layer groups. Supported
/// sources: COLR v0 (flat layers), COLR v1 (gradients, transforms, composite modes), CBDT
/// and sbix (PNG bitmaps). SVG glyphs are not drawn.
///
/// Painting happens on a small float surface the size of the glyph, which is then blended
/// onto the canvas.
final class ColorGlyphPainter {
    private let instance: FontInstance
    private let glyph: UInt32
    /// Surface position and size in canvas pixels.
    private let originX: Int, originY: Int, width: Int, height: Int
    /// Glyph extents in font units (for bitmap glyphs without their own).
    private let extents: hb_glyph_extents_t
    private var transforms: [Transform2D]
    /// Clip coverage per surface pixel (0...1); the last one is in effect.
    private var clips: [[Float]]
    /// Premultiplied RGBA (0...1) layers; groups push new ones.
    private var layers: [[Float]]

    /// Paints `glyph` of `instance` with its origin at (`x`, `baseline`) in canvas pixels.
    /// `scale` is pixels per font unit; `foreground` is used where the glyph asks for the text color.
    static func paint(
        glyph: UInt32, instance: FontInstance, x: Double, baseline: Double, scale: Double,
        foreground: RGBColor, on canvas: Canvas
    ) {
        var extents = hb_glyph_extents_t()
        let size = instance.face.unitsPerEm * scale
        var box: CGRect
        if hb_font_get_glyph_extents(instance.font, glyph, &extents) != 0, extents.width != 0, extents.height != 0 {
            // Extents: bearing from the origin, height negative (font units, y up).
            box = CGRect(
                x: x + Double(extents.x_bearing) * scale, y: baseline - Double(extents.y_bearing) * scale,
                width: Double(extents.width) * scale, height: Double(-extents.height) * scale
            ).standardized
        } else {
            box = CGRect(x: x - size * 0.25, y: baseline - size * 1.25, width: size * 1.5, height: size * 1.6)
        }
        box = box.insetBy(dx: -2, dy: -2).intersection(canvas.bounds)
        guard !box.isNull, box.width >= 1, box.height >= 1 else { return }
        let originX = Int(box.minX.rounded(.down)), originY = Int(box.minY.rounded(.down))
        let width = Int(box.maxX.rounded(.up)) - originX, height = Int(box.maxY.rounded(.up)) - originY
        guard width > 0, height > 0, width * height <= 16_000_000 else { return }

        let painter = ColorGlyphPainter(
            instance: instance, glyph: glyph, originX: originX, originY: originY, width: width, height: height,
            extents: extents,
            // Font units (y up) → surface pixels (y down).
            base: Transform2D(a: scale, b: 0, c: 0, d: -scale, tx: x - Double(originX), ty: baseline - Double(originY))
        )
        let color = foreground.hbColor
        withExtendedLifetime(painter) {
            hb_font_paint_glyph(instance.font, glyph, colorPaintFuncs, Unmanaged.passUnretained(painter).toOpaque(), 0, color)
        }
        canvas.blend(painter.layers[0], x: originX, y: originY, width: width, height: height)
    }

    private init(
        instance: FontInstance, glyph: UInt32, originX: Int, originY: Int, width: Int, height: Int,
        extents: hb_glyph_extents_t, base: Transform2D
    ) {
        self.instance = instance
        self.glyph = glyph
        self.originX = originX
        self.originY = originY
        self.width = width
        self.height = height
        self.extents = extents
        transforms = [base]
        clips = [[Float](repeating: 1, count: width * height)]
        layers = [[Float](repeating: 0, count: width * height * 4)]
    }

    private var transform: Transform2D { transforms[transforms.count - 1] }

    // MARK: - Transforms and clips

    fileprivate func pushTransform(_ next: Transform2D) {
        transforms.append(next.then(transform))
    }

    fileprivate func popTransform() {
        if transforms.count > 1 { transforms.removeLast() }
    }

    fileprivate func pushClip(glyph clipGlyph: UInt32) {
        let t = transform
        var rasterizer = PathRasterizer()
        func point(_ x: Float, _ y: Float) -> (Double, Double) {
            let p = t.apply(Double(x), Double(y))
            return (p.x, p.y)
        }
        for command in instance.outline(clipGlyph) {
            switch command {
            case let .move(x, y): let p = point(x, y); rasterizer.move(to: p.0, p.1)
            case let .line(x, y): let p = point(x, y); rasterizer.line(to: p.0, p.1)
            case let .quad(cx, cy, x, y):
                let c = point(cx, cy), p = point(x, y); rasterizer.quad(c.0, c.1, to: p.0, p.1)
            case let .cubic(c1x, c1y, c2x, c2y, x, y):
                let c1 = point(c1x, c1y), c2 = point(c2x, c2y), p = point(x, y)
                rasterizer.cubic(c1.0, c1.1, c2.0, c2.1, to: p.0, p.1)
            case .close: rasterizer.close()
            }
        }
        pushClip(rasterizer)
    }

    fileprivate func pushClip(rectangle xMin: Float, _ yMin: Float, _ xMax: Float, _ yMax: Float) {
        let t = transform
        var rasterizer = PathRasterizer()
        let corners = [(xMin, yMin), (xMax, yMin), (xMax, yMax), (xMin, yMax)].map { t.apply(Double($0.0), Double($0.1)) }
        rasterizer.move(to: corners[0].x, corners[0].y)
        for corner in corners.dropFirst() { rasterizer.line(to: corner.x, corner.y) }
        pushClip(rasterizer)
    }

    /// The new clip is the shape intersected with the current clip.
    private func pushClip(_ rasterizer: PathRasterizer) {
        var rasterizer = rasterizer
        var clip = [Float](repeating: 0, count: width * height)
        if let coverage = rasterizer.rasterize() {
            let current = clips[clips.count - 1]
            for row in 0..<coverage.height {
                let y = coverage.originY + row
                guard y >= 0 && y < height else { continue }
                for column in 0..<coverage.width {
                    let x = coverage.originX + column
                    guard x >= 0 && x < width else { continue }
                    let index = y * width + x
                    clip[index] = min(1, coverage.values[row * coverage.width + column]) * current[index]
                }
            }
        }
        clips.append(clip)
    }

    fileprivate func popClip() {
        if clips.count > 1 { clips.removeLast() }
    }

    // MARK: - Fills

    /// Paints `color(x, y)` (premultiplied, from surface pixel centers) through the current clip.
    private func fill(_ color: (Double, Double) -> SIMD4<Float>) {
        let clip = clips[clips.count - 1]
        var layer = layers.removeLast()
        layer.withUnsafeMutableBufferPointer { layer in
            clip.withUnsafeBufferPointer { clip in
                for y in 0..<height {
                    for x in 0..<width {
                        let index = y * width + x
                        let coverage = clip[index]
                        guard coverage > 0 else { continue }
                        let source = color(Double(x) + 0.5, Double(y) + 0.5) * coverage
                        guard source.w > 0 else { continue }
                        let offset = index * 4
                        let inverse = 1 - source.w
                        layer[offset] = source.x + layer[offset] * inverse
                        layer[offset + 1] = source.y + layer[offset + 1] * inverse
                        layer[offset + 2] = source.z + layer[offset + 2] * inverse
                        layer[offset + 3] = source.w + layer[offset + 3] * inverse
                    }
                }
            }
        }
        layers.append(layer)
    }

    fileprivate func paintColor(_ color: hb_color_t) {
        let premultiplied = premultipliedColor(color)
        fill { _, _ in premultiplied }
    }

    fileprivate func paintLinearGradient(_ line: ColorLine, _ p0: SIMD2<Double>, _ p1: SIMD2<Double>, _ p2: SIMD2<Double>) {
        guard let toFont = transform.inverted else { return }
        // The gradient runs from p0 towards p1, with color lines perpendicular to p0→p2
        // (OpenType COLR): project p1 onto the normal of p0→p2.
        let direction = p2 - p0
        let normal = SIMD2(-direction.y, direction.x)
        let normalLength = (normal * normal).sum()
        let end = normalLength > 1e-12 ? p0 + normal * (((p1 - p0) * normal).sum() / normalLength) : p1
        let axis = end - p0
        let axisLength = (axis * axis).sum()
        guard axisLength > 1e-12 else { return }
        fill { x, y in
            let p = toFont.apply(x, y)
            return line.color(at: ((SIMD2(p.x, p.y) - p0) * axis).sum() / axisLength)
        }
    }

    fileprivate func paintRadialGradient(_ line: ColorLine, _ c0: SIMD2<Double>, _ r0: Double, _ c1: SIMD2<Double>, _ r1: Double) {
        guard let toFont = transform.inverted else { return }
        // Two-point conical gradient: the largest t with |p - c(t)| = r(t) and r(t) >= 0.
        let cd = c1 - c0, dr = r1 - r0
        let a = (cd * cd).sum() - dr * dr
        let transparent = SIMD4<Float>(repeating: 0)
        fill { x, y in
            let p = toFont.apply(x, y)
            let pd = SIMD2(p.x, p.y) - c0
            let b = (pd * cd).sum() + r0 * dr
            let c = (pd * pd).sum() - r0 * r0
            var t: Double
            if abs(a) < 1e-9 {
                guard abs(b) > 1e-12 else { return transparent }
                t = c / (2 * b)
            } else {
                let discriminant = b * b - a * c
                guard discriminant >= 0 else { return transparent }
                let root = discriminant.squareRoot()
                let t1 = (b + root) / a, t2 = (b - root) / a
                t = max(t1, t2)
                if r0 + t * dr < 0 { t = min(t1, t2) }
            }
            guard r0 + t * dr >= 0 else { return transparent }
            return line.color(at: t)
        }
    }

    fileprivate func paintSweepGradient(_ line: ColorLine, _ center: SIMD2<Double>, _ start: Double, _ end: Double) {
        guard let toFont = transform.inverted, abs(end - start) > 1e-9 else { return }
        fill { x, y in
            let p = toFont.apply(x, y)
            // Counter-clockwise angle in font space (y up), 0...2π.
            var angle = atan2(p.y - center.y, p.x - center.x)
            if angle < 0 { angle += 2 * .pi }
            return line.color(at: (angle - start) / (end - start))
        }
    }

    /// Draws a PNG (CBDT, sbix) or raw BGRA bitmap into the glyph's extents.
    fileprivate func paintImage(_ blob: OpaquePointer?, width imageWidth: UInt32, height imageHeight: UInt32,
                                format: hb_tag_t, extents given: UnsafeMutablePointer<hb_glyph_extents_t>?) -> Bool {
        guard let blob else { return false }
        var length: UInt32 = 0
        guard let bytes = hb_blob_get_data(blob, &length), length > 0 else { return false }
        let data = Data(bytes: bytes, count: Int(length))
        let image: RasterImage
        if format == fontTag("png ") {
            guard let decoded = try? ImageCodec.decode(data, from: "color glyph") else { return false }
            image = decoded
        } else if format == fontTag("BGRA"), imageWidth > 0, imageHeight > 0, Int(length) == Int(imageWidth * imageHeight) * 4 {
            var pixels = [UInt8](data)
            for index in stride(from: 0, to: pixels.count, by: 4) { pixels.swapAt(index, index + 2) }
            image = RasterImage(width: Int(imageWidth), height: Int(imageHeight), pixels: pixels)
        } else {
            return false // SVG and unknown formats
        }
        let box = given?.pointee ?? extents
        guard box.width != 0, box.height != 0 else { return false }
        // Image pixels → font units (top-left at the bearing, height negative = downwards) → surface.
        let toSurface = Transform2D.scale(Double(box.width) / Double(image.width), Double(box.height) / Double(image.height))
            .then(.translation(Double(box.x_bearing), Double(box.y_bearing)))
            .then(transform)
        let scratch = Canvas(width: width, height: height)
        let clip = clips[clips.count - 1].map { UInt8(max(0, min(255, $0 * 255 + 0.5))) }
        scratch.draw(image, transform: toSurface, mask: (AlphaMask(width: width, height: height, values: clip), .identity))
        var layer = layers.removeLast()
        for index in 0..<(width * height) {
            let offset = index * 4
            let alpha = Float(scratch.pixels[offset + 3]) / 255
            guard alpha > 0 else { continue }
            let inverse = 1 - alpha
            for channel in 0..<4 {
                layer[offset + channel] = Float(scratch.pixels[offset + channel]) / 255 + layer[offset + channel] * inverse
            }
        }
        layers.append(layer)
        return true
    }

    // MARK: - Groups

    fileprivate func pushGroup() {
        layers.append([Float](repeating: 0, count: width * height * 4))
    }

    fileprivate func popGroup(_ mode: hb_paint_composite_mode_t) {
        guard layers.count > 1 else { return }
        let source = layers.removeLast()
        var destination = layers.removeLast()
        Compositing.apply(mode, source: source, onto: &destination)
        layers.append(destination)
    }
}

// MARK: - Colors and color lines

private func premultipliedColor(_ color: hb_color_t) -> SIMD4<Float> {
    let alpha = Float(color & 0xFF) / 255
    let red = Float((color >> 8) & 0xFF) / 255, green = Float((color >> 16) & 0xFF) / 255, blue = Float((color >> 24) & 0xFF) / 255
    return SIMD4(red * alpha, green * alpha, blue * alpha, alpha)
}

extension RGBColor {
    /// As a HarfBuzz color (BGRA packed), opaque.
    var hbColor: hb_color_t {
        func byte(_ value: Double) -> UInt32 { UInt32(max(0, min(255, (value * 255).rounded()))) }
        return byte(blue) << 24 | byte(green) << 16 | byte(red) << 8 | 0xFF
    }
}

/// A gradient's color stops, sampled from a lookup table.
private struct ColorLine {
    private var table: [SIMD4<Float>] = []
    private var first = 0.0, last = 1.0
    private var extend = HB_PAINT_EXTEND_PAD
    private static let steps = 1024

    init(_ line: UnsafeMutablePointer<hb_color_line_t>?) {
        guard let line else { return }
        var count: UInt32 = 0
        let total = hb_color_line_get_color_stops(line, 0, &count, nil)
        guard total > 0 else { return }
        var stops = [hb_color_stop_t](repeating: hb_color_stop_t(), count: Int(total))
        count = total
        _ = hb_color_line_get_color_stops(line, 0, &count, &stops)
        stops = Array(stops.prefix(Int(count))).sorted { $0.offset < $1.offset }
        guard !stops.isEmpty else { return }
        extend = hb_color_line_get_extend(line)
        first = Double(stops[0].offset)
        last = Double(stops[stops.count - 1].offset)
        let colors = stops.map { premultipliedColor($0.color) }
        if last - first < 1e-6 {
            table = [colors[colors.count - 1]]
            return
        }
        // Interpolated in premultiplied space, so transparent stops don't bleed dark fringes.
        table = (0..<Self.steps).map { step in
            let offset = first + (last - first) * Double(step) / Double(Self.steps - 1)
            guard let upper = stops.firstIndex(where: { Double($0.offset) >= offset }) else { return colors[colors.count - 1] }
            if upper == 0 { return colors[0] }
            let a = Double(stops[upper - 1].offset), b = Double(stops[upper].offset)
            let fraction = Float(b - a < 1e-9 ? 1 : (offset - a) / (b - a))
            return colors[upper - 1] * (1 - fraction) + colors[upper] * fraction
        }
    }

    func color(at t: Double) -> SIMD4<Float> {
        guard !table.isEmpty else { return SIMD4(repeating: 0) }
        if table.count == 1 { return table[0] }
        let span = last - first
        var u = (t - first) / span
        switch extend {
        case HB_PAINT_EXTEND_REPEAT:
            u -= u.rounded(.down)
        case HB_PAINT_EXTEND_REFLECT:
            u = u.truncatingRemainder(dividingBy: 2)
            if u < 0 { u += 2 }
            if u > 1 { u = 2 - u }
        default:
            u = min(1, max(0, u))
        }
        guard u.isFinite else { return table[0] }
        return table[Int(u * Double(Self.steps - 1) + 0.5)]
    }
}

// MARK: - Compositing

/// Porter-Duff operators and W3C blend modes on premultiplied RGBA (0...1).
private enum Compositing {
    static func apply(_ mode: hb_paint_composite_mode_t, source: [Float], onto destination: inout [Float]) {
        for offset in stride(from: 0, to: destination.count, by: 4) {
            let s = SIMD4(source[offset], source[offset + 1], source[offset + 2], source[offset + 3])
            let d = SIMD4(destination[offset], destination[offset + 1], destination[offset + 2], destination[offset + 3])
            let r = composite(mode, s, d)
            destination[offset] = r.x; destination[offset + 1] = r.y
            destination[offset + 2] = r.z; destination[offset + 3] = r.w
        }
    }

    private static func composite(_ mode: hb_paint_composite_mode_t, _ s: SIMD4<Float>, _ d: SIMD4<Float>) -> SIMD4<Float> {
        let sa = s.w, da = d.w
        switch mode {
        case HB_PAINT_COMPOSITE_MODE_CLEAR: return SIMD4(repeating: 0)
        case HB_PAINT_COMPOSITE_MODE_SRC: return s
        case HB_PAINT_COMPOSITE_MODE_DEST: return d
        case HB_PAINT_COMPOSITE_MODE_DEST_OVER: return s * (1 - da) + d
        case HB_PAINT_COMPOSITE_MODE_SRC_IN: return s * da
        case HB_PAINT_COMPOSITE_MODE_DEST_IN: return d * sa
        case HB_PAINT_COMPOSITE_MODE_SRC_OUT: return s * (1 - da)
        case HB_PAINT_COMPOSITE_MODE_DEST_OUT: return d * (1 - sa)
        case HB_PAINT_COMPOSITE_MODE_SRC_ATOP: return s * da + d * (1 - sa)
        case HB_PAINT_COMPOSITE_MODE_DEST_ATOP: return s * (1 - da) + d * sa
        case HB_PAINT_COMPOSITE_MODE_XOR: return s * (1 - da) + d * (1 - sa)
        case HB_PAINT_COMPOSITE_MODE_PLUS: return SIMD4(min(1, s.x + d.x), min(1, s.y + d.y), min(1, s.z + d.z), min(1, sa + da))
        case HB_PAINT_COMPOSITE_MODE_SRC_OVER: return s + d * (1 - sa)
        default: return blend(mode, s, d)
        }
    }

    /// Separable and non-separable blend modes: (1 - da)·S + (1 - sa)·D + sa·da·B(cs, cd).
    private static func blend(_ mode: hb_paint_composite_mode_t, _ s: SIMD4<Float>, _ d: SIMD4<Float>) -> SIMD4<Float> {
        let sa = s.w, da = d.w
        guard sa > 0 else { return d }
        guard da > 0 else { return s }
        let cs = SIMD3(s.x, s.y, s.z) / sa, cd = SIMD3(d.x, d.y, d.z) / da
        let b: SIMD3<Float>
        switch mode {
        case HB_PAINT_COMPOSITE_MODE_MULTIPLY: b = cs * cd
        case HB_PAINT_COMPOSITE_MODE_SCREEN: b = cs + cd - cs * cd
        case HB_PAINT_COMPOSITE_MODE_OVERLAY: b = map(cd, cs, hardLight)
        case HB_PAINT_COMPOSITE_MODE_DARKEN: b = SIMD3(min(cs.x, cd.x), min(cs.y, cd.y), min(cs.z, cd.z))
        case HB_PAINT_COMPOSITE_MODE_LIGHTEN: b = SIMD3(max(cs.x, cd.x), max(cs.y, cd.y), max(cs.z, cd.z))
        case HB_PAINT_COMPOSITE_MODE_COLOR_DODGE: b = map(cs, cd) { s, d in d == 0 ? 0 : (s >= 1 ? 1 : min(1, d / (1 - s))) }
        case HB_PAINT_COMPOSITE_MODE_COLOR_BURN: b = map(cs, cd) { s, d in d >= 1 ? 1 : (s <= 0 ? 0 : 1 - min(1, (1 - d) / s)) }
        case HB_PAINT_COMPOSITE_MODE_HARD_LIGHT: b = map(cs, cd, hardLight)
        case HB_PAINT_COMPOSITE_MODE_SOFT_LIGHT: b = map(cs, cd, softLight)
        case HB_PAINT_COMPOSITE_MODE_DIFFERENCE: b = SIMD3(abs(cs.x - cd.x), abs(cs.y - cd.y), abs(cs.z - cd.z))
        case HB_PAINT_COMPOSITE_MODE_EXCLUSION: b = cs + cd - 2 * cs * cd
        case HB_PAINT_COMPOSITE_MODE_HSL_HUE: b = setLuminosity(setSaturation(cs, saturation(cd)), luminosity(cd))
        case HB_PAINT_COMPOSITE_MODE_HSL_SATURATION: b = setLuminosity(setSaturation(cd, saturation(cs)), luminosity(cd))
        case HB_PAINT_COMPOSITE_MODE_HSL_COLOR: b = setLuminosity(cs, luminosity(cd))
        case HB_PAINT_COMPOSITE_MODE_HSL_LUMINOSITY: b = setLuminosity(cd, luminosity(cs))
        default: return s + d * (1 - sa)
        }
        let color = (1 - da) * SIMD3(s.x, s.y, s.z) + (1 - sa) * SIMD3(d.x, d.y, d.z) + sa * da * b
        return SIMD4(color, sa + da - sa * da)
    }

    private static func map(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ f: (Float, Float) -> Float) -> SIMD3<Float> {
        SIMD3(f(a.x, b.x), f(a.y, b.y), f(a.z, b.z))
    }

    private static func hardLight(_ s: Float, _ d: Float) -> Float {
        s <= 0.5 ? d * 2 * s : d + (2 * s - 1) - d * (2 * s - 1)
    }

    private static func softLight(_ s: Float, _ d: Float) -> Float {
        if s <= 0.5 { return d - (1 - 2 * s) * d * (1 - d) }
        let g = d <= 0.25 ? ((16 * d - 12) * d + 4) * d : d.squareRoot()
        return d + (2 * s - 1) * (g - d)
    }

    private static func luminosity(_ c: SIMD3<Float>) -> Float { 0.3 * c.x + 0.59 * c.y + 0.11 * c.z }

    private static func setLuminosity(_ c: SIMD3<Float>, _ l: Float) -> SIMD3<Float> {
        let shifted = c + (l - luminosity(c))
        let lum = luminosity(shifted)
        let lo = min(shifted.x, shifted.y, shifted.z), hi = max(shifted.x, shifted.y, shifted.z)
        var result = shifted
        if lo < 0 { result = lum + (result - lum) * lum / (lum - lo) }
        if hi > 1 { result = lum + (result - lum) * (1 - lum) / (hi - lum) }
        return result
    }

    private static func saturation(_ c: SIMD3<Float>) -> Float { max(c.x, c.y, c.z) - min(c.x, c.y, c.z) }

    private static func setSaturation(_ c: SIMD3<Float>, _ s: Float) -> SIMD3<Float> {
        let lo = min(c.x, c.y, c.z), hi = max(c.x, c.y, c.z)
        guard hi > lo else { return SIMD3(repeating: 0) }
        return (c - lo) * s / (hi - lo)
    }
}

// MARK: - HarfBuzz callbacks

private func painter(_ data: UnsafeMutableRawPointer?) -> ColorGlyphPainter {
    Unmanaged<ColorGlyphPainter>.fromOpaque(data!).takeUnretainedValue()
}

/// Paint callbacks forwarding to the `ColorGlyphPainter` passed as paint data. Made
/// immutable before first use, so sharing it between threads is safe.
nonisolated(unsafe) private let colorPaintFuncs: OpaquePointer = {
    let funcs = hb_paint_funcs_create()!
    hb_paint_funcs_set_push_transform_func(funcs, { _, data, xx, yx, xy, yy, dx, dy, _ in
        painter(data).pushTransform(Transform2D(
            a: Double(xx), b: Double(yx), c: Double(xy), d: Double(yy), tx: Double(dx), ty: Double(dy)
        ))
    }, nil, nil)
    hb_paint_funcs_set_pop_transform_func(funcs, { _, data, _ in painter(data).popTransform() }, nil, nil)
    hb_paint_funcs_set_push_clip_glyph_func(funcs, { _, data, glyph, _, _ in painter(data).pushClip(glyph: glyph) }, nil, nil)
    hb_paint_funcs_set_push_clip_rectangle_func(funcs, { _, data, xMin, yMin, xMax, yMax, _ in
        painter(data).pushClip(rectangle: xMin, yMin, xMax, yMax)
    }, nil, nil)
    hb_paint_funcs_set_pop_clip_func(funcs, { _, data, _ in painter(data).popClip() }, nil, nil)
    hb_paint_funcs_set_color_func(funcs, { _, data, _, color, _ in painter(data).paintColor(color) }, nil, nil)
    hb_paint_funcs_set_image_func(funcs, { _, data, image, width, height, format, _, extents, _ in
        painter(data).paintImage(image, width: width, height: height, format: format, extents: extents) ? 1 : 0
    }, nil, nil)
    hb_paint_funcs_set_linear_gradient_func(funcs, { _, data, line, x0, y0, x1, y1, x2, y2, _ in
        painter(data).paintLinearGradient(
            ColorLine(line), SIMD2(Double(x0), Double(y0)), SIMD2(Double(x1), Double(y1)), SIMD2(Double(x2), Double(y2))
        )
    }, nil, nil)
    hb_paint_funcs_set_radial_gradient_func(funcs, { _, data, line, x0, y0, r0, x1, y1, r1, _ in
        painter(data).paintRadialGradient(
            ColorLine(line), SIMD2(Double(x0), Double(y0)), Double(r0), SIMD2(Double(x1), Double(y1)), Double(r1)
        )
    }, nil, nil)
    hb_paint_funcs_set_sweep_gradient_func(funcs, { _, data, line, x0, y0, start, end, _ in
        painter(data).paintSweepGradient(ColorLine(line), SIMD2(Double(x0), Double(y0)), Double(start), Double(end))
    }, nil, nil)
    hb_paint_funcs_set_push_group_func(funcs, { _, data, _ in painter(data).pushGroup() }, nil, nil)
    hb_paint_funcs_set_pop_group_func(funcs, { _, data, mode, _ in painter(data).popGroup(mode) }, nil, nil)
    hb_paint_funcs_make_immutable(funcs)
    return funcs
}()

// MARK: - Canvas

extension Canvas {
    /// Blends a premultiplied float RGBA surface (0...1) over the canvas at (`x`, `y`).
    func blend(_ surface: [Float], x originX: Int, y originY: Int, width surfaceWidth: Int, height surfaceHeight: Int) {
        pixels.withUnsafeMutableBufferPointer { dst in
            for row in 0..<surfaceHeight {
                let y = originY + row
                guard y >= 0 && y < height else { continue }
                for column in 0..<surfaceWidth {
                    let x = originX + column
                    guard x >= 0 && x < width else { continue }
                    let source = (row * surfaceWidth + column) * 4
                    let alpha = min(1, max(0, surface[source + 3]))
                    guard alpha > 0 else { continue }
                    let target = (y * width + x) * 4
                    let inverse = 1 - alpha
                    for channel in 0..<4 {
                        let value = min(1, max(0, surface[source + channel])) * 255 + Float(dst[target + channel]) * inverse
                        dst[target + channel] = UInt8(max(0, min(255, value + 0.5)))
                    }
                }
            }
        }
    }
}
