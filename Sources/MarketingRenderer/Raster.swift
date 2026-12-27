import CPixels
#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

// A small, platform-independent raster engine: 8-bit premultiplied RGBA images,
// affine image drawing with good resampling, masks, layers and coverage fills.
// Everything uses top-left coordinates (y grows downwards), in pixels.

/// Affine transform: x' = a·x + c·y + tx, y' = b·x + d·y + ty.
struct Transform2D: Equatable {
    var a = 1.0, b = 0.0, c = 0.0, d = 1.0, tx = 0.0, ty = 0.0

    static let identity = Transform2D()

    static func translation(_ x: Double, _ y: Double) -> Transform2D {
        Transform2D(tx: x, ty: y)
    }

    static func scale(_ x: Double, _ y: Double) -> Transform2D {
        Transform2D(a: x, d: y)
    }

    /// Rotation around the origin; positive degrees turn clockwise on screen (y points down).
    static func rotation(degrees: Double) -> Transform2D {
        let radians = degrees * .pi / 180
        let cosine = cos(radians), sine = sin(radians)
        return Transform2D(a: cosine, b: sine, c: -sine, d: cosine)
    }

    /// Rotation around `pivot`.
    static func rotation(degrees: Double, around pivot: CGPoint) -> Transform2D {
        translation(-pivot.x, -pivot.y)
            .then(rotation(degrees: degrees))
            .then(translation(pivot.x, pivot.y))
    }

    /// Maps a rect of `size` (at the origin) onto `rect`.
    static func mapping(size: CGSize, to rect: CGRect) -> Transform2D {
        scale(rect.width / size.width, rect.height / size.height).then(translation(rect.minX, rect.minY))
    }

    /// `self` first, then `next`.
    func then(_ next: Transform2D) -> Transform2D {
        Transform2D(
            a: a * next.a + b * next.c,
            b: a * next.b + b * next.d,
            c: c * next.a + d * next.c,
            d: c * next.b + d * next.d,
            tx: tx * next.a + ty * next.c + next.tx,
            ty: tx * next.b + ty * next.d + next.ty
        )
    }

    var inverted: Transform2D? {
        let determinant = a * d - b * c
        guard abs(determinant) > 1e-12 else { return nil }
        return Transform2D(
            a: d / determinant,
            b: -b / determinant,
            c: -c / determinant,
            d: a / determinant,
            tx: (c * ty - d * tx) / determinant,
            ty: (b * tx - a * ty) / determinant
        )
    }

    func apply(_ x: Double, _ y: Double) -> (x: Double, y: Double) {
        (a * x + c * y + tx, b * x + d * y + ty)
    }

    /// How much the x and y axes of the source are stretched.
    var axisScales: (x: Double, y: Double) {
        ((a * a + b * b).squareRoot(), (c * c + d * d).squareRoot())
    }

    /// Bounding box of `rect` after the transform.
    func boundingBox(of rect: CGRect) -> CGRect {
        let corners = [
            apply(rect.minX, rect.minY), apply(rect.maxX, rect.minY),
            apply(rect.minX, rect.maxY), apply(rect.maxX, rect.maxY),
        ]
        let xs = corners.map(\.x), ys = corners.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }
}

/// 8-bit RGBA image with premultiplied alpha, rows from the top.
struct RasterImage {
    let width: Int
    let height: Int
    var pixels: [UInt8]
    /// Set on images kept by a `RenderCache`: their downscaled versions are kept there too.
    /// Only valid while `pixels` is the cached buffer (see `validCacheTag`).
    var cacheTag: RenderCache.ImageTag?

    /// `cacheTag` if the pixels are still the cached ones. The cache keeps its own copy, so
    /// changing a copy's pixels moves them to a new buffer (copy-on-write) and the tag no
    /// longer matches.
    var validCacheTag: RenderCache.ImageTag? {
        guard let tag = cacheTag else { return nil }
        return tag.storage == pixelStorage ? tag : nil
    }

    /// Address of the pixel buffer, which identifies it between copies.
    var pixelStorage: UInt {
        pixels.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }
    }

    init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(pixels.count == width * height * 4)
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    /// A transparent image, or one filled with `color` (straight, not premultiplied).
    init(width: Int, height: Int, color: (r: UInt8, g: UInt8, b: UInt8, a: UInt8) = (0, 0, 0, 0)) {
        self.width = width
        self.height = height
        let alpha = Int(color.a)
        let pixel: [UInt8] = [
            UInt8((Int(color.r) * alpha + 127) / 255), UInt8((Int(color.g) * alpha + 127) / 255),
            UInt8((Int(color.b) * alpha + 127) / 255), color.a,
        ]
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        if color.a != 0 {
            pixels.withUnsafeMutableBufferPointer { buffer in
                for index in stride(from: 0, to: buffer.count, by: 4) {
                    buffer[index] = pixel[0]; buffer[index + 1] = pixel[1]
                    buffer[index + 2] = pixel[2]; buffer[index + 3] = pixel[3]
                }
            }
        }
        self.pixels = pixels
    }

    var size: CGSize { CGSize(width: width, height: height) }

    /// The alpha channel.
    var alpha: [UInt8] {
        var result = [UInt8](repeating: 0, count: width * height)
        pixels.withUnsafeBufferPointer { source in
            for index in 0..<result.count { result[index] = source[index * 4 + 3] }
        }
        return result
    }

    /// The image cropped to columns `x..<x+width`, full height.
    func croppingColumns(_ x: Int, _ newWidth: Int) -> RasterImage {
        var result = [UInt8](repeating: 0, count: newWidth * height * 4)
        pixels.withUnsafeBufferPointer { source in
            result.withUnsafeMutableBufferPointer { target in
                for row in 0..<height {
                    let from = (row * width + x) * 4, to = row * newWidth * 4
                    for index in 0..<(newWidth * 4) { target[to + index] = source[from + index] }
                }
            }
        }
        return RasterImage(width: newWidth, height: height, pixels: result)
    }

    /// Same shape (alpha), every pixel in `color`.
    func tinted(_ color: RGBColor) -> RasterImage {
        var result = pixels
        let r = Int(color.red * 255 + 0.5), g = Int(color.green * 255 + 0.5), b = Int(color.blue * 255 + 0.5)
        result.withUnsafeMutableBufferPointer { buffer in
            for index in stride(from: 0, to: buffer.count, by: 4) {
                let alpha = Int(buffer[index + 3])
                buffer[index] = UInt8((r * alpha + 127) / 255)
                buffer[index + 1] = UInt8((g * alpha + 127) / 255)
                buffer[index + 2] = UInt8((b * alpha + 127) / 255)
            }
        }
        return RasterImage(width: width, height: height, pixels: result)
    }

    /// Area-averaging downscale (each target pixel averages exactly the source area it covers).
    /// Sizes larger than the source in a dimension keep that dimension.
    /// Images kept by a `RenderCache` are downscaled once per target size.
    func downscaled(width newWidth: Int, height newHeight: Int) -> RasterImage {
        let targetWidth = max(1, min(width, newWidth)), targetHeight = max(1, min(height, newHeight))
        if targetWidth == width && targetHeight == height { return self }
        if let tag = validCacheTag, let cache = tag.cache {
            return cache.downscaled(tag, width: targetWidth, height: targetHeight) {
                areaAveraged(width: targetWidth, height: targetHeight)
            }
        }
        return areaAveraged(width: targetWidth, height: targetHeight)
    }

    /// `downscaled` without the cache; both sizes are at most the source size.
    private func areaAveraged(width targetWidth: Int, height targetHeight: Int) -> RasterImage {
        // Horizontal pass, then vertical pass, both in Float.
        let horizontal = Self.boxWeights(source: width, target: targetWidth)
        let vertical = Self.boxWeights(source: height, target: targetHeight)
        var temporary = [Float](repeating: 0, count: targetWidth * height * 4)
        pixels.withUnsafeBufferPointer { source in
            temporary.withUnsafeMutableBufferPointer { target in
                for row in 0..<height {
                    let sourceRow = row * width * 4, targetRow = row * targetWidth * 4
                    for (column, taps) in horizontal.enumerated() {
                        var r: Float = 0, g: Float = 0, b: Float = 0, a: Float = 0
                        for (index, weight) in taps {
                            let offset = sourceRow + index * 4
                            r += Float(source[offset]) * weight; g += Float(source[offset + 1]) * weight
                            b += Float(source[offset + 2]) * weight; a += Float(source[offset + 3]) * weight
                        }
                        let offset = targetRow + column * 4
                        target[offset] = r; target[offset + 1] = g; target[offset + 2] = b; target[offset + 3] = a
                    }
                }
            }
        }
        var result = [UInt8](repeating: 0, count: targetWidth * targetHeight * 4)
        temporary.withUnsafeBufferPointer { source in
            result.withUnsafeMutableBufferPointer { target in
                for (row, taps) in vertical.enumerated() {
                    let targetRow = row * targetWidth * 4
                    for column in 0..<(targetWidth * 4) {
                        var value: Float = 0
                        for (index, weight) in taps { value += source[index * targetWidth * 4 + column] * weight }
                        target[targetRow + column] = UInt8(max(0, min(255, value + 0.5)))
                    }
                }
            }
        }
        return RasterImage(width: targetWidth, height: targetHeight, pixels: result)
    }

    /// For each target index, the source indexes it covers and their weights (summing to 1).
    private static func boxWeights(source: Int, target: Int) -> [[(Int, Float)]] {
        let ratio = Double(source) / Double(target)
        return (0..<target).map { index in
            let start = Double(index) * ratio, end = start + ratio
            var taps: [(Int, Float)] = []
            var position = Int(start)
            while Double(position) < end && position < source {
                let covered = min(end, Double(position + 1)) - max(start, Double(position))
                if covered > 0 { taps.append((position, Float(covered / ratio))) }
                position += 1
            }
            return taps
        }
    }
}

/// 8-bit single-channel coverage image (e.g. a clip mask), rows from the top.
struct AlphaMask {
    let width: Int
    let height: Int
    var values: [UInt8]
}

/// Coverage (0...1) of a rasterized shape, for the pixels of `rect` (integer canvas pixels).
struct Coverage {
    let originX: Int
    let originY: Int
    let width: Int
    let height: Int
    var values: [Float]
}

/// Which 8x8 tiles of an image have any non-transparent pixel, to tell in O(1) whether a
/// bicubic sample (a 4x4 footprint, clamped at the edges like `sampleBicubic`) reads only
/// transparent pixels.
struct TransparentTiles {
    static let tileShift = 3
    let width: Int
    let height: Int
    let columns: Int
    /// true where the tile has a pixel with alpha > 0.
    let occupied: [Bool]

    init?(_ image: RasterImage) {
        let width = image.width, height = image.height
        let columns = (width + 7) >> Self.tileShift
        let rows = (height + 7) >> Self.tileShift
        var occupied = [Bool](repeating: false, count: columns * rows)
        var anyClear = false
        image.pixels.withUnsafeBufferPointer { pixels in
            for y in 0..<height {
                let tileRow = (y >> Self.tileShift) * columns
                for x in 0..<width {
                    if pixels[(y * width + x) * 4 + 3] != 0 {
                        occupied[tileRow + (x >> Self.tileShift)] = true
                    } else {
                        anyClear = true
                    }
                }
            }
        }
        // Nothing to skip in an image without transparent pixels.
        guard anyClear else { return nil }
        self.width = width
        self.height = height
        self.columns = columns
        self.occupied = occupied
    }

    /// Whether every pixel `sampleBicubic` reads at (x, y) is transparent.
    func isClear(around x: Double, _ y: Double) -> Bool {
        isClear(Tap(x + 0.5, count: width), Tap(y + 0.5, count: height))
    }

    @inline(__always)
    func isClear(_ x: Tap, _ y: Tap) -> Bool {
        for row in (y.first >> Self.tileShift)...(y.last >> Self.tileShift) {
            for column in (x.first >> Self.tileShift)...(x.last >> Self.tileShift) where occupied[row * columns + column] { return false }
        }
        return true
    }
}

/// What a bicubic sample reads along one axis: four neighboring pixels (repeating the edge
/// pixels past the edge) and their weights.
struct Tap {
    let index: SIMD4<Int32>
    let weights: SIMD4<Float>
    /// Right on the center of a pixel: the sample is `index[1]` alone.
    let isExact: Bool
    /// How much of the canvas pixel the image covers along this axis (distance to its edge).
    let cover: Double

    @inline(__always) var first: Int { Int(index[0]) }
    @inline(__always) var last: Int { Int(index[3]) }

    /// `position` is on the image (pixel 0 spans 0...1) of `count` pixels along this axis.
    /// `edgeScale`: canvas pixels per source pixel.
    @inline(__always)
    init(_ position: Double, count: Int, edgeScale: Double = 1) {
        cover = min(1, min(position, Double(count) - position) * edgeScale + 0.5)
        let center = position - 0.5
        let start = floor(center)
        let base = Int32(start), limit = Int32(count - 1)
        index = SIMD4(
            min(limit, max(0, base - 1)), min(limit, max(0, base)), min(limit, max(0, base + 1)), min(limit, max(0, base + 2))
        )
        let t = Float(center - start)
        isExact = t == 0
        let t2 = t * t, t3 = t2 * t
        // Catmull-Rom.
        weights = SIMD4(
            -0.5 * t3 + t2 - 0.5 * t,
            1.5 * t3 - 2.5 * t2 + 1,
            -1.5 * t3 + 2 * t2 + 0.5 * t,
            0.5 * t3 - 0.5 * t2
        )
    }
}

/// The drawing surface: an 8-bit premultiplied RGBA bitmap.
final class Canvas {
    let width: Int
    let height: Int
    var pixels: [UInt8]

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        pixels = [UInt8](repeating: 0, count: width * height * 4)
    }

    /// Starts from what `image` shows.
    init(_ image: RasterImage) {
        width = image.width
        height = image.height
        pixels = image.pixels
    }

    var bounds: CGRect { CGRect(x: 0, y: 0, width: width, height: height) }

    var image: RasterImage { RasterImage(width: width, height: height, pixels: pixels) }

    /// Fills the whole canvas with a color (replacing what is there). `alpha` below 1 leaves
    /// the canvas (partly) transparent; pixels are stored premultiplied.
    func fill(_ color: RGBColor, alpha: Double = 1) {
        let a = max(0, min(1, alpha))
        let r = UInt8(color.red * a * 255 + 0.5), g = UInt8(color.green * a * 255 + 0.5), b = UInt8(color.blue * a * 255 + 0.5)
        let coverage = UInt8(a * 255 + 0.5)
        pixels.withUnsafeMutableBufferPointer { buffer in
            for index in stride(from: 0, to: buffer.count, by: 4) {
                buffer[index] = r; buffer[index + 1] = g; buffer[index + 2] = b; buffer[index + 3] = coverage
            }
        }
    }

    /// Integer pixel area touched by `rect`, clipped to the canvas; nil when empty.
    private func pixelArea(_ rect: CGRect) -> (x0: Int, y0: Int, x1: Int, y1: Int)? {
        guard rect.width.isFinite, rect.height.isFinite, !rect.isNull else { return nil }
        let x0 = max(0, Int(floor(rect.minX))), y0 = max(0, Int(floor(rect.minY)))
        let x1 = min(width, Int(ceil(rect.maxX))), y1 = min(height, Int(ceil(rect.maxY)))
        return x0 < x1 && y0 < y1 ? (x0, y0, x1, y1) : nil
    }

    /// Skips bicubic samples that read only transparent pixels (same output); off only to
    /// compare against the plain path in tests.
    @TaskLocal static var skipsTransparentSamples = true

    /// Draws `image` mapped onto the canvas by `transform` (image pixels → canvas pixels),
    /// with `opacity` and an optional clip `mask` placed by its own transform.
    /// Shrinking uses area averaging; enlarging and rotation use bicubic sampling.
    func draw(_ image: RasterImage, transform: Transform2D, opacity: Double = 1, mask: (AlphaMask, Transform2D)? = nil) {
        guard opacity > 0, image.width > 0, image.height > 0 else { return }
        // Shrink first so that sampling never skips source pixels.
        var source = image
        var toCanvas = transform
        let scales = transform.axisScales
        let targetWidth = Int((Double(image.width) * scales.x).rounded(.up))
        let targetHeight = Int((Double(image.height) * scales.y).rounded(.up))
        if targetWidth < image.width || targetHeight < image.height {
            source = timed("downscaling") { image.downscaled(width: targetWidth, height: targetHeight) }
            toCanvas = Transform2D.scale(Double(image.width) / Double(source.width), Double(image.height) / Double(source.height))
                .then(transform)
        }
        guard let fromCanvas = toCanvas.inverted,
              let area = pixelArea(toCanvas.boundingBox(of: CGRect(origin: .zero, size: source.size)).insetBy(dx: -2, dy: -2))
        else { return }
        let maskFromCanvas = mask.flatMap { $0.1.inverted }
        let alpha = Float(min(1, opacity))
        // Where every source pixel a sample reads is transparent, bicubic gives exactly 0:
        // such samples are skipped (e.g. a frame's see-through screen), same result.
        let transparency = Self.skipsTransparentSamples ? TransparentTiles(source) : nil
        // Canvas pixels per source pixel, for antialiasing the image's own edges.
        let edgeScale = toCanvas.axisScales

        // Without rotation a column has the same place in the image in every row (and a row in
        // every column): its samples are worked out once.
        let isUpright = Self.reusesColumns && fromCanvas.b == 0 && fromCanvas.c == 0
        func column(_ x: Int, _ y: Int) -> Tap {
            Tap(fromCanvas.apply(Double(x) + 0.5, Double(y) + 0.5).x, count: source.width, edgeScale: edgeScale.x)
        }
        func row(_ x: Int, _ y: Int) -> Tap {
            Tap(fromCanvas.apply(Double(x) + 0.5, Double(y) + 0.5).y, count: source.height, edgeScale: edgeScale.y)
        }
        let columns = isUpright ? (area.x0..<area.x1).map { column($0, area.y0) } : []

        source.pixels.withUnsafeBufferPointer { src in
            pixels.withUnsafeMutableBufferPointer { dst in
                columns.withUnsafeBufferPointer { columns in
                    for y in area.y0..<area.y1 {
                        let uprightRow = isUpright ? row(area.x0, y) : nil
                        if let uprightRow, uprightRow.cover <= 0 { continue }
                        for x in area.x0..<area.x1 {
                            let tapX = isUpright ? columns[x - area.x0] : column(x, y)
                            let tapY = uprightRow ?? row(x, y)
                            if tapX.cover <= 0 || tapY.cover <= 0 { continue }
                            // The mask first: where it is 0 the pixel is skipped either way,
                            // without the 16 bicubic reads.
                            var factor = alpha * Float(tapX.cover * tapY.cover)
                            if let mask, let maskFromCanvas {
                                let maskPoint = maskFromCanvas.apply(Double(x) + 0.5, Double(y) + 0.5)
                                factor *= Self.sampleMask(mask.0, maskPoint.x - 0.5, maskPoint.y - 0.5)
                                if factor <= 0 { continue }
                            }
                            if let transparency, transparency.isClear(tapX, tapY) { continue }
                            var sample = Self.sampleBicubic(src, source.width, tapX, tapY)
                            if sample.w <= 0 { continue }
                            if factor < 1 { sample *= factor }
                            Self.blend(dst, (y * width + x) * 4, sample)
                        }
                    }
                }
            }
        }
    }

    /// Works out the samples of an upright image once per column instead of per pixel (same
    /// output); off only to compare against the plain path in tests.
    @TaskLocal static var reusesColumns = true

    /// Draws `image` in perspective, clipped to `mask`: the image fills `rect` on a flat screen
    /// of size `screen`, and `projection` puts that screen on the canvas. `maskBounds` is the
    /// part of the mask that isn't empty, in mask pixels.
    ///
    /// The image is shrunk to twice its largest size on the canvas (so the far end of the
    /// screen skips few source pixels and the near end stays sharp), then every canvas pixel
    /// averages four bicubic samples. Past its edge the image repeats its edge pixels: only
    /// the mask cuts the shape, so the background can't show as a line inside the frame.
    func draw(
        _ image: RasterImage, in rect: CGRect, projection: Projection, screen: CGSize,
        mask: AlphaMask, maskBounds: CGRect, maskTransform: Transform2D
    ) {
        guard image.width > 0, image.height > 0, rect.width > 0, rect.height > 0,
              let topLeft = projection.apply(0, 0), let topRight = projection.apply(screen.width, 0),
              let bottomRight = projection.apply(screen.width, screen.height), let bottomLeft = projection.apply(0, screen.height)
        else { return }
        func distance(_ p: (x: Double, y: Double), _ q: (x: Double, y: Double)) -> Double {
            ((p.x - q.x) * (p.x - q.x) + (p.y - q.y) * (p.y - q.y)).squareRoot()
        }
        // Pixels of the image's two sides at twice the longest screen edge on the canvas.
        func target(_ edges: (Double, Double), _ length: Double, _ screenLength: Double, limit: Int) -> Int {
            let pixels = 2 * max(edges.0, edges.1) * length / screenLength
            return pixels < Double(limit) ? Int(pixels.rounded(.up)) : limit
        }
        let source = timed("downscaling") {
            image.downscaled(
                width: target((distance(topLeft, topRight), distance(bottomLeft, bottomRight)), rect.width, screen.width, limit: image.width),
                height: target((distance(topLeft, bottomLeft), distance(topRight, bottomRight)), rect.height, screen.height, limit: image.height)
            )
        }
        // The mask fades over two pixel rings around the screen.
        guard let fromCanvas = projection.after(.mapping(size: source.size, to: rect)).inverted,
              let maskFromCanvas = maskTransform.inverted,
              let area = pixelArea(maskTransform.boundingBox(of: maskBounds.insetBy(dx: -3, dy: -3)))
        else { return }
        let offsets: [(Double, Double)] = [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)]

        source.pixels.withUnsafeBufferPointer { src in
            pixels.withUnsafeMutableBufferPointer { dst in
                for y in area.y0..<area.y1 {
                    for x in area.x0..<area.x1 {
                        let maskPoint = maskFromCanvas.apply(Double(x) + 0.5, Double(y) + 0.5)
                        let factor = Self.sampleMask(mask, maskPoint.x - 0.5, maskPoint.y - 0.5) / Float(offsets.count)
                        if factor <= 0 { continue }
                        var sum = SIMD4<Float>()
                        for offset in offsets {
                            guard let point = fromCanvas.apply(Double(x) + offset.0, Double(y) + offset.1) else { continue }
                            // Near the horizon a point can be far away: keep it in the range of Int.
                            sum += Self.sampleBicubic(
                                src, source.width,
                                Tap(max(-1.5, min(Double(source.width) + 2.5, point.x)), count: source.width),
                                Tap(max(-1.5, min(Double(source.height) + 2.5, point.y)), count: source.height)
                            )
                        }
                        if sum.w <= 0 { continue }
                        Self.blend(dst, (y * width + x) * 4, sum * factor)
                    }
                }
            }
        }
    }

    /// Composites another canvas of the same size over this one with `opacity`.
    func composite(_ layer: Canvas, opacity: Double) {
        composite(layer.image, x: 0, y: 0, opacity: opacity)
    }

    /// Composites an image over this canvas with its top-left corner at (`x`, `y`).
    func composite(_ layer: RasterImage, x originX: Int, y originY: Int, opacity: Double) {
        guard opacity > 0 else { return }
        let alpha = Float(min(1, opacity))
        let x0 = max(0, originX), y0 = max(0, originY)
        let x1 = min(width, originX + layer.width), y1 = min(height, originY + layer.height)
        guard x0 < x1, y0 < y1 else { return }
        layer.pixels.withUnsafeBufferPointer { src in
            pixels.withUnsafeMutableBufferPointer { dst in
                for y in y0..<y1 {
                    for x in x0..<x1 {
                        let offset = ((y - originY) * layer.width + (x - originX)) * 4
                        guard src[offset + 3] != 0 else { continue }
                        // Nothing shows through an opaque pixel.
                        if alpha == 1, src[offset + 3] == 255 {
                            (dst.baseAddress! + (y * width + x) * 4).update(from: src.baseAddress! + offset, count: 4)
                            continue
                        }
                        Self.blend(dst, (y * width + x) * 4, Self.pixel(src, offset) * alpha)
                    }
                }
            }
        }
    }

    /// Paints `color` where `coverage` says, e.g. rasterized text, faded by `opacity`.
    func fill(_ coverage: Coverage, color: RGBColor, opacity: Double = 1) {
        guard opacity > 0 else { return }
        let fade = Float(min(1, opacity))
        let color = SIMD4(Float(color.red * 255), Float(color.green * 255), Float(color.blue * 255), 255)
        coverage.values.withUnsafeBufferPointer { values in
            pixels.withUnsafeMutableBufferPointer { dst in
                for row in 0..<coverage.height {
                    let y = coverage.originY + row
                    guard y >= 0 && y < height else { continue }
                    for column in 0..<coverage.width {
                        let x = coverage.originX + column
                        guard x >= 0 && x < width else { continue }
                        let amount = min(1, values[row * coverage.width + column]) * fade
                        guard amount > 0 else { continue }
                        Self.blend(dst, (y * width + x) * 4, color * amount)
                    }
                }
            }
        }
    }

    // MARK: - Pixel helpers

    /// The pixel at `offset` as 0...255 values.
    @inline(__always)
    private static func pixel(_ pixels: UnsafeBufferPointer<UInt8>, _ offset: Int) -> SIMD4<Float> {
        pixels_load(pixels.baseAddress! + offset)
    }

    /// Source-over blend of a premultiplied (0...255) color into the pixel at `offset`.
    @inline(__always)
    private static func blend(_ dst: UnsafeMutableBufferPointer<UInt8>, _ offset: Int, _ color: SIMD4<Float>) {
        let target = dst.baseAddress! + offset
        pixels_store(target, pixels_clamp(color + pixels_load(target) * (1 - color.w / 255) + 0.5, 255))
    }

    /// Catmull-Rom bicubic sample of an image `width` pixels wide. Taps past the edge
    /// repeat the edge pixels; the caller fades the image's outline by its coverage.
    @inline(__always)
    private static func sampleBicubic(_ pixels: UnsafeBufferPointer<UInt8>, _ width: Int, _ x: Tap, _ y: Tap) -> SIMD4<Float> {
        var sum = SIMD4<Float>()
        if x.isExact && y.isExact {
            sum = pixel(pixels, (Int(y.index[1]) * width + Int(x.index[1])) * 4)
        } else {
            for j in 0..<4 {
                let row = Int(y.index[j]) * width
                let weightY = y.weights[j]
                for i in 0..<4 { sum += pixel(pixels, (row + Int(x.index[i])) * 4) * (x.weights[i] * weightY) }
            }
        }
        // Bicubic can overshoot: keep a valid premultiplied color.
        let alpha = max(0, min(255, sum.w))
        return pixels_clamp(sum, alpha)
    }

    /// Bilinear mask sample (0...1) at pixel-center coordinates; outside the mask is 0.
    @inline(__always)
    private static func sampleMask(_ mask: AlphaMask, _ x: Double, _ y: Double) -> Float {
        let left = floor(x), top = floor(y)
        guard left >= -1, top >= -1, left < Double(mask.width), top < Double(mask.height) else { return 0 }
        let x0 = Int(left), y0 = Int(top)
        let fx = Float(x - left), fy = Float(y - top)
        return mask.values.withUnsafeBufferPointer { values in
            func value(_ px: Int, _ py: Int) -> Float {
                guard px >= 0, py >= 0, px < mask.width, py < mask.height else { return 0 }
                return Float(values[py * mask.width + px])
            }
            let top = value(x0, y0) * (1 - fx) + value(x0 + 1, y0) * fx
            let bottom = value(x0, y0 + 1) * (1 - fx) + value(x0 + 1, y0 + 1) * fx
            return (top * (1 - fy) + bottom * fy) / 255
        }
    }
}
