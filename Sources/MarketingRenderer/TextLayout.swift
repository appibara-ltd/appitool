#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// Lines of text fitted into a box, ready to draw.
struct TextBlock {
    var lines: [ShapedLine]
    var fontSize: Double
    var ascent: Double
    var descent: Double
    /// Distance between baselines.
    var lineAdvance: Double
    var rightToLeft: Bool
    var truncated: Bool

    var height: Double {
        lines.isEmpty ? 0 : ascent + Double(lines.count - 1) * lineAdvance + descent
    }

    var missingCharacters: Set<Character> {
        lines.reduce(into: Set<Character>()) { $0.formUnion($1.missingCharacters) }
    }

    /// Draws the block with its top-left corner at `box.origin` (top-left canvas coordinates).
    /// Left-to-right text is aligned to the left edge, right-to-left text to the right edge.
    func draw(in canvas: Canvas, box: CGRect, color: RGBColor) {
        var drawing = TextDrawing()
        for (index, line) in lines.enumerated() {
            let baseline = box.minY + ascent + Double(index) * lineAdvance
            drawing.add(line, x: box.minX + penOffset(line, box: box), baseline: baseline)
        }
        drawing.draw(in: canvas, color: color)
    }

    /// The area the text actually covers inside `box` (top-left coordinates).
    func bounds(in box: CGRect) -> CGRect {
        var result = CGRect.null
        for (index, line) in lines.enumerated() {
            let top = box.minY + Double(index) * lineAdvance
            let x = box.minX + penOffset(line, box: box)
            result = result.union(CGRect(x: x, y: top, width: line.width, height: ascent + descent))
        }
        return result
    }

    private func penOffset(_ line: ShapedLine, box: CGRect) -> Double {
        rightToLeft ? box.width - line.width : 0
    }
}

/// Text to draw in one color: plain glyphs are collected into one outline fill; color
/// glyphs (emoji) are painted afterwards in their own colors.
struct TextDrawing {
    private var rasterizer = PathRasterizer()
    private var colorGlyphs: [(instance: FontInstance, glyph: UInt32, x: Double, baseline: Double, scale: Double)] = []

    mutating func add(_ line: ShapedLine, x: Double, baseline: Double) {
        var found: [(PlacedGlyph, Double, Double)] = []
        GlyphOutlines.add(line, x: x, baseline: baseline, to: &rasterizer) { found.append(($0, $1, $2)) }
        for (placed, originX, originY) in found {
            colorGlyphs.append((line.font.instance(placed.face), placed.glyph, originX, originY, line.font.scale(placed.face)))
        }
    }

    /// `color` fills the plain glyphs and is the "text color" parts of color glyphs may use.
    mutating func draw(in canvas: Canvas, color: RGBColor) {
        if let coverage = rasterizer.rasterize() { canvas.fill(coverage, color: color) }
        for glyph in colorGlyphs {
            ColorGlyphPainter.paint(
                glyph: glyph.glyph, instance: glyph.instance, x: glyph.x, baseline: glyph.baseline,
                scale: glyph.scale, foreground: color, on: canvas
            )
        }
    }
}

/// Adds glyph outlines of shaped lines to a rasterizer.
enum GlyphOutlines {
    /// Color glyphs are handed to `colorGlyph` (with their origin) instead, when given.
    static func add(
        _ line: ShapedLine, x: Double, baseline: Double, to rasterizer: inout PathRasterizer,
        colorGlyph: ((PlacedGlyph, Double, Double) -> Void)? = nil
    ) {
        for placed in line.glyphs {
            let scale = line.font.scale(placed.face)
            let originX = x + placed.x, originY = baseline + placed.y
            if let colorGlyph, line.font.instance(placed.face).isColorGlyph(placed.glyph) {
                colorGlyph(placed, originX, originY)
                continue
            }
            func point(_ px: Float, _ py: Float) -> (Double, Double) {
                (originX + Double(px) * scale, originY - Double(py) * scale)
            }
            for command in line.font.instance(placed.face).outline(placed.glyph) {
                switch command {
                case let .move(px, py):
                    let p = point(px, py); rasterizer.move(to: p.0, p.1)
                case let .line(px, py):
                    let p = point(px, py); rasterizer.line(to: p.0, p.1)
                case let .quad(cx, cy, px, py):
                    let c = point(cx, cy), p = point(px, py); rasterizer.quad(c.0, c.1, to: p.0, p.1)
                case let .cubic(c1x, c1y, c2x, c2y, px, py):
                    let c1 = point(c1x, c1y), c2 = point(c2x, c2y), p = point(px, py)
                    rasterizer.cubic(c1.0, c1.1, c2.0, c2.1, to: p.0, p.1)
                case .close:
                    rasterizer.close()
                }
            }
            rasterizer.close()
        }
    }
}

enum TextLayout {
    /// Fits `text` into `box`: shrinks the font from `maxSize` down to `minSize` until
    /// it fits in `maxLines` lines and the box height. If it still doesn't fit at
    /// `minSize`, the last visible line is truncated with "…".
    static func fit(
        _ text: String,
        in box: CGRect,
        maxSize: Double,
        minSize: Double,
        lineHeight: Double,
        maxLines: Int,
        weight: FontWeight,
        fonts: FontProvider,
        rightToLeft: Bool
    ) -> TextBlock? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, box.width > 0, box.height > 0 else { return nil }

        var size = maxSize
        while true {
            let font = fonts.font(size: size, weight: weight)
            let lines = breakLines(text, font: font, width: box.width, rightToLeft: rightToLeft, limit: maxLines + 1)
            let block = makeBlock(lines: lines, font: font, lineHeight: lineHeight, rightToLeft: rightToLeft)
            if lines.count <= maxLines && block.height <= box.height {
                return block
            }
            if size <= minSize { break }
            size = max(minSize, size * 0.95)
        }

        // Still too long at the minimum size: keep as many lines as fit and truncate the last one.
        let font = fonts.font(size: minSize, weight: weight)
        let advance = minSize * lineHeight
        let linesByHeight = Int(((box.height - font.ascent - font.descent) / advance).rounded(.down)) + 1
        let allowed = max(1, min(maxLines, linesByHeight))
        let lines = breakLines(text, font: font, width: box.width, rightToLeft: rightToLeft, limit: allowed, truncateLast: true)
        var block = makeBlock(lines: lines, font: font, lineHeight: lineHeight, rightToLeft: rightToLeft)
        block.truncated = true
        return block
    }

    private static func makeBlock(lines: [ShapedLine], font: Font, lineHeight: Double, rightToLeft: Bool) -> TextBlock {
        TextBlock(
            lines: lines,
            fontSize: font.size,
            ascent: font.ascent,
            descent: font.descent,
            lineAdvance: font.size * lineHeight,
            rightToLeft: rightToLeft,
            truncated: false
        )
    }

    /// Breaks text into lines of at most `width` (greedy, at break opportunities; a word
    /// wider than the line is split between characters). `\n` forces a break. With
    /// `limit`, stops after that many lines; with `truncateLast`, the last line gets the
    /// rest of the text, truncated with "…" if needed.
    static func breakLines(
        _ text: String,
        font: Font,
        width: Double,
        rightToLeft: Bool,
        limit: Int = .max,
        truncateLast: Bool = false
    ) -> [ShapedLine] {
        let paragraphs = text.components(separatedBy: "\n")
        var lines: [ShapedLine] = []
        for (paragraphIndex, paragraph) in paragraphs.enumerated() {
            let characters = Array(paragraph)
            let breaks = LineBreaks.opportunities(characters) + [characters.count]
            var start = 0
            if characters.isEmpty {
                if lines.count >= limit { return lines }
                lines.append(TextShaper.shape("", font: font, rightToLeft: rightToLeft))
                continue
            }
            while start < characters.count {
                if lines.count >= limit { return lines }
                if truncateLast && lines.count == limit - 1 {
                    let rest = ([String(characters[start...])] + paragraphs[(paragraphIndex + 1)...])
                        .joined(separator: " ")
                        .trimmingCharacters(in: .whitespaces)
                    lines.append(truncated(rest, font: font, width: width, rightToLeft: rightToLeft))
                    return lines
                }
                func line(_ end: Int) -> ShapedLine {
                    TextShaper.shape(trimmed(characters[start..<end]), font: font, rightToLeft: rightToLeft)
                }
                var end: Int?
                var best: ShapedLine?
                for candidate in breaks where candidate > start {
                    let shaped = line(candidate)
                    if shaped.width <= width {
                        end = candidate
                        best = shaped
                    } else {
                        break
                    }
                }
                if end == nil {
                    // The first word alone is too wide: split it between characters.
                    var cut = start + 1
                    best = line(cut)
                    while cut < characters.count {
                        let shaped = line(cut + 1)
                        if shaped.width > width { break }
                        cut += 1
                        best = shaped
                    }
                    end = cut
                }
                lines.append(best!)
                start = end!
                while start < characters.count && characters[start].isWhitespace { start += 1 }
            }
        }
        return lines
    }

    /// One line of `text`, cut at the end with "…" so it fits `width`.
    static func truncated(_ text: String, font: Font, width: Double, rightToLeft: Bool) -> ShapedLine {
        let full = TextShaper.shape(text, font: font, rightToLeft: rightToLeft)
        if full.width <= width { return full }
        let characters = Array(text)
        var low = 0, high = characters.count
        var best = TextShaper.shape("…", font: font, rightToLeft: rightToLeft)
        while low < high {
            let middle = (low + high + 1) / 2
            let candidate = TextShaper.shape(trimmed(characters[0..<middle]) + "…", font: font, rightToLeft: rightToLeft)
            if candidate.width <= width {
                low = middle
                best = candidate
            } else {
                high = middle - 1
            }
        }
        return best
    }

    private static func trimmed(_ characters: ArraySlice<Character>) -> String {
        String(characters).trimmingCharacters(in: .whitespaces)
    }
}
