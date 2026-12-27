#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// Projective transform, which can draw a rectangle onto any four (convex) corners:
/// x' = (a·x + b·y + c) / w, y' = (d·x + e·y + f) / w, w = g·x + h·y + i.
struct Projection {
    var a: Double, b: Double, c: Double
    var d: Double, e: Double, f: Double
    var g: Double, h: Double, i: Double

    /// Maps a rect of `size` (at the origin) onto `corners`: top left, top right, bottom
    /// right, bottom left. nil when the corners don't form a surface.
    init?(from size: CGSize, to corners: [CGPoint]) {
        guard corners.count == 4, size.width > 0, size.height > 0 else { return nil }
        let (p0, p1, p2, p3) = (corners[0], corners[1], corners[2], corners[3])
        let sx = p0.x - p1.x + p2.x - p3.x, sy = p0.y - p1.y + p2.y - p3.y
        let dx1 = p1.x - p2.x, dy1 = p1.y - p2.y, dx2 = p3.x - p2.x, dy2 = p3.y - p2.y
        let determinant = dx1 * dy2 - dy1 * dx2
        guard abs(determinant) > 1e-12 else { return nil }
        let gu = (sx * dy2 - sy * dx2) / determinant
        let hv = (dx1 * sy - dy1 * sx) / determinant
        // From the unit square, with x and y divided by the size.
        a = (p1.x - p0.x + gu * p1.x) / size.width
        b = (p3.x - p0.x + hv * p3.x) / size.height
        c = p0.x
        d = (p1.y - p0.y + gu * p1.y) / size.width
        e = (p3.y - p0.y + hv * p3.y) / size.height
        f = p0.y
        g = gu / size.width
        h = hv / size.height
        i = 1
    }

    private init(_ a: Double, _ b: Double, _ c: Double, _ d: Double, _ e: Double, _ f: Double, _ g: Double, _ h: Double, _ i: Double) {
        (self.a, self.b, self.c, self.d, self.e, self.f, self.g, self.h, self.i) = (a, b, c, d, e, f, g, h, i)
    }

    /// `first`, then `self`.
    func after(_ first: Transform2D) -> Projection {
        Projection(
            a * first.a + b * first.b, a * first.c + b * first.d, a * first.tx + b * first.ty + c,
            d * first.a + e * first.b, d * first.c + e * first.d, d * first.tx + e * first.ty + f,
            g * first.a + h * first.b, g * first.c + h * first.d, g * first.tx + h * first.ty + i
        )
    }

    /// `self` first, then `next`.
    func then(_ next: Transform2D) -> Projection {
        Projection(
            next.a * a + next.c * d + next.tx * g, next.a * b + next.c * e + next.tx * h, next.a * c + next.c * f + next.tx * i,
            next.b * a + next.d * d + next.ty * g, next.b * b + next.d * e + next.ty * h, next.b * c + next.d * f + next.ty * i,
            g, h, i
        )
    }

    var inverted: Projection? {
        let ca = e * i - f * h, cb = f * g - d * i, cc = d * h - e * g
        let determinant = a * ca + b * cb + c * cc
        guard determinant.isFinite, abs(determinant) > 1e-18 else { return nil }
        return Projection(
            ca / determinant, (c * h - b * i) / determinant, (b * f - c * e) / determinant,
            cb / determinant, (a * i - c * g) / determinant, (c * d - a * f) / determinant,
            cc / determinant, (b * g - a * h) / determinant, (a * e - b * d) / determinant
        )
    }

    /// nil for points behind the viewer, which have no place on the surface.
    @inline(__always)
    func apply(_ x: Double, _ y: Double) -> (x: Double, y: Double)? {
        let w = g * x + h * y + i
        guard w > 0 else { return nil }
        return ((a * x + b * y + c) / w, (d * x + e * y + f) / w)
    }
}
