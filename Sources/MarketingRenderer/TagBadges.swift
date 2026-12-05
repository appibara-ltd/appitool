#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// The two laurel branch images.
struct LaurelArt {
    let leading: RasterImage
    let trailing: RasterImage

    /// Transparent columns on the left and right of each branch are cut off, so empty
    /// margins in the PNG don't take up width in the tag row. The height is kept as is.
    init(leading: RasterImage, trailing: RasterImage) {
        self.leading = Self.trimmingSides(leading)
        self.trailing = Self.trimmingSides(trailing)
    }

    private init(trimmed leading: RasterImage, _ trailing: RasterImage) {
        self.leading = leading
        self.trailing = trailing
    }

    static func trimmingSides(_ image: RasterImage) -> RasterImage {
        var minX = image.width, maxX = -1
        image.pixels.withUnsafeBufferPointer { pixels in
            for y in 0..<image.height {
                let row = y * image.width
                for x in 0..<image.width where pixels[(row + x) * 4 + 3] > 0 {
                    minX = min(minX, x)
                    maxX = max(maxX, x)
                }
            }
        }
        guard maxX >= minX, minX > 0 || maxX < image.width - 1 else { return image }
        return image.croppingColumns(minX, maxX - minX + 1)
    }

    /// Copies of the branches recolored with `color`, keeping their alpha (shape).
    func tinted(_ color: RGBColor) -> LaurelArt {
        LaurelArt(trimmed: leading.tinted(color), trailing.tinted(color))
    }
}

/// One measured tag: its text lines and, for the laurel style, the branch sizes.
struct TagBadge {
    static let lineHeight = 1.1
    /// Space between a laurel branch and the text, as a fraction of the branch height.
    static let laurelGap = 0.06

    var lines: [ShapedLine]
    var ascent: Double
    var descent: Double
    var lineAdvance: Double
    var laurel: Bool
    var leadingSize: CGSize = .zero
    var trailingSize: CGSize = .zero
    var rightToLeft: Bool

    var lineWidths: [Double] { lines.map(\.width) }
    var textWidth: Double { lineWidths.max() ?? 0 }
    var textHeight: Double { lines.isEmpty ? 0 : ascent + Double(lines.count - 1) * lineAdvance + descent }
    var gap: Double { laurel ? max(leadingSize.height, trailingSize.height) * Self.laurelGap : 0 }
    var width: Double { laurel ? leadingSize.width + gap + textWidth + gap + trailingSize.width : textWidth }
    var height: Double { max(textHeight, leadingSize.height, trailingSize.height) }
    var missingCharacters: Set<Character> { lines.reduce(into: Set<Character>()) { $0.formUnion($1.missingCharacters) } }

    /// Measures a tag. Text is split into at most `maxLines` balanced lines (narrowest
    /// width that fits, never breaking inside a word); `\n` forces a break. If the text is
    /// taller than `maxHeight` the font shrinks to fit. Laurel branches are as tall as `maxHeight`.
    static func measure(
        text: String, style: TagStyle, maxLines: Int, maxHeight: Double,
        fontSize: Double, weight: FontWeight, fonts: FontProvider, laurel: LaurelArt?, rightToLeft: Bool
    ) -> TagBadge? {
        var paragraphs = text.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !paragraphs.isEmpty else { return nil }
        let maxLines = max(1, maxLines)
        if paragraphs.count > maxLines {
            // More forced breaks than allowed lines: join the rest into the last line.
            paragraphs = Array(paragraphs[..<(maxLines - 1)]) + [paragraphs[(maxLines - 1)...].joined(separator: " ")]
        }

        var size = fontSize
        var badge: TagBadge?
        for _ in 0..<4 {
            let font = fonts.font(size: size, weight: weight)
            let measured = TagBadge(
                lines: balancedLines(paragraphs, maxLines: maxLines, font: font, rightToLeft: rightToLeft),
                ascent: font.ascent, descent: font.descent,
                lineAdvance: size * lineHeight, laurel: false, rightToLeft: rightToLeft
            )
            badge = measured
            if measured.textHeight <= maxHeight || size < 1 { break }
            size *= maxHeight / measured.textHeight * 0.98
        }
        guard var result = badge else { return nil }

        if style == .laurel, let laurel {
            result.laurel = true
            result.leadingSize = scaled(laurel.leading, toHeight: maxHeight)
            result.trailingSize = scaled(laurel.trailing, toHeight: maxHeight)
        }
        return result
    }

    private static func scaled(_ image: RasterImage, toHeight height: Double) -> CGSize {
        CGSize(width: height * Double(image.width) / Double(image.height), height: height)
    }

    /// Lines for the paragraphs using the narrowest width that needs at most `maxLines` lines in total.
    private static func balancedLines(_ paragraphs: [String], maxLines: Int, font: Font, rightToLeft: Bool) -> [ShapedLine] {
        func lines(width: Double) -> [ShapedLine] {
            paragraphs.flatMap { TextLayout.breakLines($0, font: font, width: width, rightToLeft: rightToLeft) }
        }
        let fullWidths = paragraphs.map { TextShaper.shape($0, font: font, rightToLeft: rightToLeft).width }
        // Never narrower than the longest word, so words are not broken.
        let longestWord = paragraphs
            .flatMap { $0.split(whereSeparator: \.isWhitespace) }
            .map { TextShaper.shape(String($0), font: font, rightToLeft: rightToLeft).width }
            .max() ?? 0

        var high = (fullWidths.max() ?? 0) + 1
        if paragraphs.count < maxLines {
            var low = max(1, longestWord)
            for _ in 0..<24 where high - low > 0.5 {
                let middle = (low + high) / 2
                if lines(width: middle).count <= maxLines { high = middle } else { low = middle }
            }
            high = max(high, longestWord + 1)
        }
        return lines(width: high)
    }
}

/// Tags placed on their row.
struct TagRow {
    struct Item {
        var badge: TagBadge
        /// Badge area (top-left coordinates), as tall as the slot.
        var rect: CGRect
    }

    var items: [Item]
    var dropped: RenderWarning?

    /// The area the tags actually cover (for picking the text color).
    var bounds: CGRect {
        items.reduce(CGRect.null) { result, item in
            let height = item.badge.height
            return result.union(CGRect(x: item.rect.minX, y: item.rect.midY - height / 2, width: item.rect.width, height: height))
        }
    }

    var missingCharacters: Set<Character> { items.reduce(into: Set<Character>()) { $0.formUnion($1.badge.missingCharacters) } }

    /// Places as many badges as fit in `box` on one row.
    static func layout(
        _ badges: [TagBadge], in box: CGRect, minGap: Double,
        distribution: MarketingLayout.TagSlot.Distribution, rightToLeft: Bool
    ) -> TagRow {
        var fitting: [TagBadge] = []
        var used = 0.0
        for badge in badges {
            let needed = used + (fitting.isEmpty ? 0 : minGap) + badge.width
            if needed > box.width { break }
            fitting.append(badge)
            used = needed
        }

        let totalWidth = fitting.reduce(0) { $0 + $1.width }
        let gap: Double
        switch distribution {
        case .spaceBetween:
            gap = fitting.count > 1 ? (box.width - totalWidth) / Double(fitting.count - 1) : 0
        case .leading:
            gap = minGap
        }

        // Right-to-left layouts start from the right edge.
        var items: [Item] = []
        var x = rightToLeft ? box.maxX : box.minX
        for badge in fitting {
            let left = rightToLeft ? x - badge.width : x
            items.append(Item(badge: badge, rect: CGRect(x: left, y: box.minY, width: badge.width, height: box.height)))
            x += rightToLeft ? -(badge.width + gap) : badge.width + gap
        }
        let dropped: RenderWarning? = fitting.count < badges.count ? .tagsDropped(drawn: fitting.count, total: badges.count) : nil
        return TagRow(items: items, dropped: dropped)
    }

    /// Draws text and (tinted) laurels in `color`.
    func draw(in canvas: Canvas, color: RGBColor, laurel: LaurelArt?) {
        let tinted = laurel?.tinted(color)
        var drawing = TextDrawing()
        for item in items {
            let badge = item.badge
            var textLeft = item.rect.minX
            if badge.laurel, let tinted {
                let leading = CGRect(
                    x: item.rect.minX, y: item.rect.midY - badge.leadingSize.height / 2,
                    width: badge.leadingSize.width, height: badge.leadingSize.height
                )
                let trailing = CGRect(
                    x: item.rect.maxX - badge.trailingSize.width, y: item.rect.midY - badge.trailingSize.height / 2,
                    width: badge.trailingSize.width, height: badge.trailingSize.height
                )
                canvas.draw(tinted.leading, transform: .mapping(size: tinted.leading.size, to: leading))
                canvas.draw(tinted.trailing, transform: .mapping(size: tinted.trailing.size, to: trailing))
                textLeft += badge.leadingSize.width + badge.gap
            }
            // Laurel text is centered between the branches; plain text follows the writing direction.
            let flush = badge.laurel ? 0.5 : (badge.rightToLeft ? 1 : 0)
            let top = item.rect.midY - badge.textHeight / 2
            for (index, line) in badge.lines.enumerated() {
                let baseline = top + badge.ascent + Double(index) * badge.lineAdvance
                let x = textLeft + (badge.textWidth - line.width) * flush
                drawing.add(line, x: x, baseline: baseline)
            }
        }
        drawing.draw(in: canvas, color: color)
    }
}
