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
    var alignment: TextAlignment = .leading
    var truncated: Bool

    var height: Double {
        lines.isEmpty ? 0 : ascent + Double(lines.count - 1) * lineAdvance + descent + lines.extraHeight
    }

    var missingCharacters: Set<Character> {
        lines.reduce(into: Set<Character>()) { $0.formUnion($1.missingCharacters) }
    }

    /// Whether any drawn glyph has no color of its own (and so needs the slot's text color).
    var usesSlotColor: Bool {
        lines.contains { line in line.glyphs.contains { line.styles[$0.style].color == nil } }
    }

    /// Draws the block with its top-left corner at `box.origin` (top-left canvas coordinates).
    /// Lines are placed by `alignment`; leading and trailing follow the writing direction.
    /// `color` is used for glyphs whose span has no color.
    func draw(in canvas: Canvas, box: CGRect, color: RGBColor) {
        var drawing = TextDrawing()
        for (index, line) in lines.enumerated() {
            let baseline = box.minY + ascent + Double(index) * lineAdvance + lines.extraOffset(index)
            drawing.add(line, x: box.minX + penOffset(line, box: box), baseline: baseline)
        }
        drawing.draw(in: canvas, color: color)
    }

    /// The area the text actually covers inside `box` (top-left coordinates).
    func bounds(in box: CGRect) -> CGRect {
        var result = CGRect.null
        for (index, line) in lines.enumerated() {
            let top = box.minY + Double(index) * lineAdvance + lines.extraOffset(index) - line.extraAscent
            let x = box.minX + penOffset(line, box: box)
            result = result.union(CGRect(x: x, y: top, width: line.width, height: ascent + descent + line.extraAscent + line.extraDescent))
        }
        return result
    }

    private func penOffset(_ line: ShapedLine, box: CGRect) -> Double {
        (box.width - line.width) * alignment.flush(rightToLeft: rightToLeft)
    }
}

extension TextAlignment {
    /// Where a line sits in the free width: 0 = left edge, 0.5 = centered, 1 = right edge.
    func flush(rightToLeft: Bool) -> Double {
        switch self {
        case .leading: return rightToLeft ? 1 : 0
        case .center: return 0.5
        case .trailing: return rightToLeft ? 0 : 1
        }
    }
}

/// Text to draw: plain glyphs are collected into one outline fill per (color, opacity);
/// color glyphs (emoji) are painted afterwards in their own colors.
struct TextDrawing {
    private struct Layer {
        /// nil uses the color passed to `draw`.
        var color: RGBColor?
        var opacity: Double
        var rasterizer = PathRasterizer()
        var colorGlyphs: [(instance: FontInstance, glyph: UInt32, x: Double, baseline: Double, scale: Double)] = []
    }

    private var layers: [Layer] = []

    mutating func add(_ line: ShapedLine, x: Double, baseline: Double) {
        for placed in line.glyphs {
            let style = line.styles.indices.contains(placed.style) ? line.styles[placed.style] : nil
            let color = style?.color, opacity = style?.opacity ?? 1
            guard opacity > 0 else { continue }
            let index: Int
            if let found = layers.firstIndex(where: { $0.color == color && $0.opacity == opacity }) {
                index = found
            } else {
                layers.append(Layer(color: color, opacity: opacity))
                index = layers.count - 1
            }
            let font = line.font(for: placed)
            let originX = x + placed.x, originY = baseline + placed.y
            if font.instance(placed.face).isColorGlyph(placed.glyph) {
                layers[index].colorGlyphs.append((font.instance(placed.face), placed.glyph, originX, originY, font.scale(placed.face)))
            } else {
                GlyphOutlines.add(placed, font: font, originX: originX, originY: originY, to: &layers[index].rasterizer)
            }
        }
    }

    /// `color` fills the glyphs without a color of their own and is the "text color"
    /// parts of their color glyphs may use.
    mutating func draw(in canvas: Canvas, color: RGBColor) {
        for index in layers.indices {
            let fill = layers[index].color ?? color
            let opacity = layers[index].opacity
            if let coverage = layers[index].rasterizer.rasterize() { canvas.fill(coverage, color: fill, opacity: opacity) }
            guard !layers[index].colorGlyphs.isEmpty else { continue }
            // Faded color glyphs are painted on their own layer first, so overlapping
            // color layers inside a glyph don't show through each other.
            let target = opacity < 1 ? Canvas(width: canvas.width, height: canvas.height) : canvas
            for glyph in layers[index].colorGlyphs {
                ColorGlyphPainter.paint(
                    glyph: glyph.glyph, instance: glyph.instance, x: glyph.x, baseline: glyph.baseline,
                    scale: glyph.scale, foreground: fill, on: target
                )
            }
            if target !== canvas { canvas.composite(target, opacity: opacity) }
        }
    }
}

/// Adds glyph outlines of shaped lines to a rasterizer.
enum GlyphOutlines {
    /// Every glyph of `line` (color glyphs included, as their outline).
    static func add(_ line: ShapedLine, x: Double, baseline: Double, to rasterizer: inout PathRasterizer) {
        for placed in line.glyphs {
            add(placed, font: line.font(for: placed), originX: x + placed.x, originY: baseline + placed.y, to: &rasterizer)
        }
    }

    /// One glyph's outline with its origin at (`originX`, `originY`).
    static func add(_ placed: PlacedGlyph, font: Font, originX: Double, originY: Double, to rasterizer: inout PathRasterizer) {
        let scale = font.scale(placed.face)
        func point(_ px: Float, _ py: Float) -> (Double, Double) {
            (originX + Double(px) * scale, originY - Double(py) * scale)
        }
        for command in font.instance(placed.face).outline(placed.glyph) {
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

enum TextLayout {
    /// Fits `text` into `box`: shrinks the font from `maxSize` down to `minSize` until
    /// it fits in `maxLines` lines and the box height. If it still doesn't fit at
    /// `minSize`, the last visible line is truncated with "…". `weight` is the slot's
    /// weight: line metrics use it, and spans without a weight are drawn with it.
    static func fit(
        _ text: StyledText,
        in box: CGRect,
        maxSize: Double,
        minSize: Double,
        lineHeight: Double,
        maxLines: Int,
        weight: FontWeight,
        fonts: FontProvider,
        rightToLeft: Bool,
        alignment: TextAlignment = .leading
    ) -> TextBlock? {
        let text = text.trimmed(newlines: true)
        guard !text.isEmpty, box.width > 0, box.height > 0 else { return nil }

        var size = maxSize
        while true {
            let font = fonts.font(size: size, weight: weight)
            let lines = breakLines(text, font: font, width: box.width, rightToLeft: rightToLeft, limit: maxLines + 1)
            let block = makeBlock(lines: lines, font: font, lineHeight: lineHeight, rightToLeft: rightToLeft, alignment: alignment)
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
        var allowed = max(1, min(maxLines, linesByHeight))
        func truncatedBlock() -> TextBlock {
            let lines = breakLines(text, font: font, width: box.width, rightToLeft: rightToLeft, limit: allowed, truncateLast: true)
            return makeBlock(lines: lines, font: font, lineHeight: lineHeight, rightToLeft: rightToLeft, alignment: alignment)
        }
        var block = truncatedBlock()
        // Lines made taller by a named font or scaled text may leave room for fewer of them.
        while allowed > 1, block.lines.extraHeight > 0, block.height > box.height {
            allowed -= 1
            block = truncatedBlock()
        }
        block.truncated = true
        return block
    }

    private static func makeBlock(lines: [ShapedLine], font: Font, lineHeight: Double, rightToLeft: Bool, alignment: TextAlignment) -> TextBlock {
        TextBlock(
            lines: lines,
            fontSize: font.size,
            ascent: font.ascent,
            descent: font.descent,
            lineAdvance: font.size * lineHeight,
            rightToLeft: rightToLeft,
            alignment: alignment,
            truncated: false
        )
    }

    /// Breaks text into lines of at most `width` (greedy, at break opportunities; a word
    /// wider than the line is split between characters). `\n` forces a break. With
    /// `limit`, stops after that many lines; with `truncateLast`, the last line gets the
    /// rest of the text, truncated with "…" if needed. Spaces at the ends of a line are
    /// dropped, so aligned lines line up with the box edges.
    static func breakLines(
        _ text: StyledText,
        font: Font,
        width: Double,
        rightToLeft: Bool,
        limit: Int = .max,
        truncateLast: Bool = false
    ) -> [ShapedLine] {
        let paragraphs = text.paragraphs()
        var lines: [ShapedLine] = []
        for (paragraphIndex, paragraph) in paragraphs.enumerated() {
            let characters = paragraph.characters
            let breaks = LineBreaks.opportunities(characters) + [characters.count]
            var start = 0
            if characters.isEmpty {
                if lines.count >= limit { return lines }
                lines.append(TextShaper.shape(paragraph, font: font, rightToLeft: rightToLeft))
                continue
            }
            while start < characters.count {
                if lines.count >= limit { return lines }
                if truncateLast && lines.count == limit - 1 {
                    let rest = StyledText.joined(
                        [paragraph[start..<characters.count]] + Array(paragraphs[(paragraphIndex + 1)...]), separator: " ", styles: text.styles
                    ).trimmed()
                    lines.append(truncated(rest, font: font, width: width, rightToLeft: rightToLeft))
                    return lines
                }
                func line(_ end: Int) -> ShapedLine {
                    TextShaper.shape(paragraph[start..<end].trimmed(), font: font, rightToLeft: rightToLeft)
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

    /// Plain text in the font's weight (tags without spans, tests).
    static func breakLines(_ text: String, font: Font, width: Double, rightToLeft: Bool) -> [ShapedLine] {
        breakLines(StyledText(text, style: TextStyle(weight: font.weight, color: nil, opacity: 1)), font: font, width: width, rightToLeft: rightToLeft)
    }

    /// One line of `text`, cut at the end with "…" so it fits `width`. The "…" takes the
    /// style of the last character kept.
    static func truncated(_ text: StyledText, font: Font, width: Double, rightToLeft: Bool) -> ShapedLine {
        let full = TextShaper.shape(text, font: font, rightToLeft: rightToLeft)
        if full.width <= width { return full }
        var low = 0, high = text.count
        var best = TextShaper.shape(text[0..<0].appending("…"), font: font, rightToLeft: rightToLeft)
        while low < high {
            let middle = (low + high + 1) / 2
            let candidate = TextShaper.shape(text[0..<middle].trimmed().appending("…"), font: font, rightToLeft: rightToLeft)
            if candidate.width <= width {
                low = middle
                best = candidate
            } else {
                high = middle - 1
            }
        }
        return best
    }
}
