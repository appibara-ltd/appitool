// CGRect, CGPoint and CGSize are used only as plain geometry values. On Linux,
// Foundation provides them with all their members; on Apple platforms the members
// (minX, width, union, ...) live in CoreGraphics, so it is imported there for them.
// No CoreGraphics drawing is used anywhere: rendering is done by `Canvas`.
#if canImport(CoreGraphics)
import CoreGraphics
#endif

#if os(WASI)
// WebAssembly builds use FoundationEssentials, which has no CGRect/CGPoint/CGSize. These
// minimal versions have the same semantics as Linux Foundation's (null rect, standardized
// edges, union/intersection), so WebAssembly renders match Linux.
struct CGPoint: Equatable, Sendable {
    var x: Double
    var y: Double
    static let zero = CGPoint(x: 0, y: 0)
}

struct CGSize: Equatable, Sendable {
    var width: Double
    var height: Double
    static let zero = CGSize(width: 0, height: 0)

    init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }

    init(width: Int, height: Int) {
        self.init(width: Double(width), height: Double(height))
    }
}

struct CGRect: Equatable, Sendable {
    var origin: CGPoint
    var size: CGSize

    init(origin: CGPoint, size: CGSize) {
        self.origin = origin
        self.size = size
    }

    init(x: Double, y: Double, width: Double, height: Double) {
        self.init(origin: CGPoint(x: x, y: y), size: CGSize(width: width, height: height))
    }

    init(x: Int, y: Int, width: Int, height: Int) {
        self.init(x: Double(x), y: Double(y), width: Double(width), height: Double(height))
    }

    static let null = CGRect(x: .infinity, y: .infinity, width: 0, height: 0)
    static let zero = CGRect(x: 0, y: 0, width: 0, height: 0)

    var width: Double { abs(size.width) }
    var height: Double { abs(size.height) }
    var minX: Double { origin.x + min(size.width, 0) }
    var midX: Double { (minX + maxX) * 0.5 }
    var maxX: Double { origin.x + max(size.width, 0) }
    var minY: Double { origin.y + min(size.height, 0) }
    var midY: Double { (minY + maxY) * 0.5 }
    var maxY: Double { origin.y + max(size.height, 0) }
    var isNull: Bool { origin.x == .infinity || origin.y == .infinity }
    var isEmpty: Bool { isNull || size.width == 0 || size.height == 0 }

    var standardized: CGRect {
        isNull ? .null : CGRect(x: minX, y: minY, width: width, height: height)
    }

    var integral: CGRect {
        if isNull { return self }
        let rect = standardized
        let x = rect.origin.x.rounded(.down)
        let y = rect.origin.y.rounded(.down)
        return CGRect(
            x: x, y: y,
            width: (rect.origin.x + rect.size.width).rounded(.up) - x,
            height: (rect.origin.y + rect.size.height).rounded(.up) - y
        )
    }

    func insetBy(dx: Double, dy: Double) -> CGRect {
        if isNull { return self }
        var rect = standardized
        rect.origin.x += dx
        rect.origin.y += dy
        rect.size.width -= 2 * dx
        rect.size.height -= 2 * dy
        return rect.size.width < 0 || rect.size.height < 0 ? .null : rect
    }

    func union(_ other: CGRect) -> CGRect {
        if isNull { return other }
        if other.isNull { return self }
        let a = standardized, b = other.standardized
        let minX = min(a.minX, b.minX), minY = min(a.minY, b.minY)
        return CGRect(x: minX, y: minY, width: max(a.maxX, b.maxX) - minX, height: max(a.maxY, b.maxY) - minY)
    }

    func intersection(_ other: CGRect) -> CGRect {
        if isNull || other.isNull { return .null }
        let a = standardized, b = other.standardized
        let aH = a.minX...a.maxX, aV = a.minY...a.maxY
        let bH = b.minX...b.maxX, bV = b.minY...b.maxY
        guard aH.overlaps(bH), aV.overlaps(bV) else { return .null }
        let h = aH.clamped(to: bH), v = aV.clamped(to: bV)
        let width = h == aH ? a.width : h == bH ? b.width : h.upperBound - h.lowerBound
        let height = v == aV ? a.height : v == bV ? b.height : v.upperBound - v.lowerBound
        return CGRect(x: h.lowerBound, y: v.lowerBound, width: width, height: height)
    }
}
#endif
