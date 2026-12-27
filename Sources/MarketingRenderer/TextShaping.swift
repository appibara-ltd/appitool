import CHarfBuzz
#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// One glyph placed on a line: `x` from the line's left edge, `y` from the baseline (down).
struct PlacedGlyph {
    var face: Int
    var glyph: UInt32
    var x: Double
    var y: Double
    /// Weight the glyph was shaped (and is drawn) with.
    var weight: FontWeight
    /// Index into the line's `styles`.
    var style: Int
}

/// A line of text shaped into positioned glyphs, in visual (left-to-right) order.
struct ShapedLine {
    var glyphs: [PlacedGlyph]
    /// Total advance width.
    var width: Double
    /// Characters none of the fonts has (drawn as the main font's missing-glyph box).
    var missingCharacters: Set<Character>
    /// The line's font at the slot weight; glyphs of other weights use `font(for:)`.
    let font: Font
    /// Styles of the text the line was shaped from (`PlacedGlyph.style` indexes them).
    var styles: [TextStyle]
    /// How far named fonts and scaled text reach above the main font's ascent and below its
    /// descent (0 when they don't, and always 0 without them).
    var extraAscent = 0.0
    var extraDescent = 0.0

    /// The font a glyph is drawn with (its own weight and size).
    func font(for glyph: PlacedGlyph) -> Font {
        font.with(weight: glyph.weight, scale: styles.indices.contains(glyph.style) ? styles[glyph.style].scale : 1)
    }
}

extension [ShapedLine] {
    /// Added to the baseline of line `index`: the extra height of the lines above it and its
    /// own extra ascent.
    func extraOffset(_ index: Int) -> Double {
        self[..<index].reduce(self[index].extraAscent) { $0 + $1.extraAscent + $1.extraDescent }
    }

    /// Extra height of all lines together.
    var extraHeight: Double { reduce(0) { $0 + $1.extraAscent + $1.extraDescent } }
}

/// Shapes text with HarfBuzz: splits it into direction runs (simplified bidi) and font
/// runs (main font, then fallbacks), shapes each run and puts them in visual order.
enum TextShaper {
    /// Text in one style: the font's weight.
    static func shape(_ text: String, font: Font, rightToLeft: Bool) -> ShapedLine {
        shape(StyledText(text, style: TextStyle(weight: font.weight, color: nil, opacity: 1)), font: font, rightToLeft: rightToLeft)
    }

    /// Styled text: runs are split where the weight, font or scale changes too (color and
    /// opacity do not split them); the whole line stays the shaping context, so letters still join
    /// (Arabic) across a style change.
    static func shape(_ styled: StyledText, font: Font, rightToLeft: Bool) -> ShapedLine {
        let text = styled.string
        let scalars = Array(text.unicodeScalars)
        guard !scalars.isEmpty else {
            return ShapedLine(glyphs: [], width: 0, missingCharacters: [], font: font, styles: styled.styles)
        }

        let directions = resolveDirections(scalars, rightToLeft: rightToLeft)
        var missing = Set<Character>()
        let styleIndices = styled.scalarStyleIndices
        let namedFaces = styled.styles.map { font.provider.face(named: $0.font) }
        let faces = chooseFaces(text, wanted: styleIndices.map { namedFaces[$0] }, font: font, missing: &missing)

        // Runs of equal direction, face, weight and scale, grouped into direction segments. Color
        // and opacity changes do not split runs (kerning and ligatures are kept); each glyph
        // takes the style of the character its cluster starts at.
        struct Run { var start: Int; var end: Int; var face: Int; var weight: FontWeight; var scale: Double }
        var segments: [(rtl: Bool, runs: [Run])] = []
        for index in scalars.indices {
            let rtl = directions[index], face = faces[index]
            let weight = styled.styles[styleIndices[index]].weight, scale = styled.styles[styleIndices[index]].scale
            if var last = segments.last, last.rtl == rtl {
                let previous = last.runs[last.runs.count - 1]
                if previous.face == face && previous.weight == weight && previous.scale == scale {
                    last.runs[last.runs.count - 1].end = index + 1
                } else {
                    last.runs.append(Run(start: index, end: index + 1, face: face, weight: weight, scale: scale))
                }
                segments[segments.count - 1] = last
            } else {
                segments.append((rtl, [Run(start: index, end: index + 1, face: face, weight: weight, scale: scale)]))
            }
        }

        // Visual order: right-to-left segments reverse their runs; a right-to-left
        // paragraph also reverses the order of the segments.
        var visualRuns: [(Run, Bool)] = []
        for segment in (rightToLeft ? segments.reversed() : segments) {
            let runs = segment.rtl ? segment.runs.reversed() : segment.runs
            visualRuns.append(contentsOf: runs.map { ($0, segment.rtl) })
        }

        let codepoints = scalars.map(\.value)
        var glyphs: [PlacedGlyph] = []
        var pen = 0.0
        var extraAscent = 0.0, extraDescent = 0.0
        for (run, rtl) in visualRuns {
            let weight = run.weight
            let runFont = font.with(weight: weight, scale: run.scale)
            let instance = runFont.instance(run.face)
            let scale = runFont.scale(run.face)
            // A named font brings its own line metrics; other scaled text keeps the main font's.
            if run.face >= font.provider.defaultFaceCount {
                let metrics = instance.verticalMetrics
                extraAscent = max(extraAscent, metrics.ascender * scale - font.ascent)
                extraDescent = max(extraDescent, metrics.descender * scale - font.descent)
            } else if run.scale > 1 {
                extraAscent = max(extraAscent, font.ascent * (run.scale - 1))
                extraDescent = max(extraDescent, font.descent * (run.scale - 1))
            }
            guard let buffer = hb_buffer_create() else { continue }
            defer { hb_buffer_destroy(buffer) }
            // The whole text is passed as context so that Arabic letters join across runs.
            codepoints.withUnsafeBufferPointer { pointer in
                hb_buffer_add_utf32(buffer, pointer.baseAddress, Int32(pointer.count), UInt32(run.start), Int32(run.end - run.start))
            }
            hb_buffer_set_direction(buffer, rtl ? HB_DIRECTION_RTL : HB_DIRECTION_LTR)
            hb_buffer_guess_segment_properties(buffer)
            hb_shape(instance.font, buffer, nil, 0)
            var count: UInt32 = 0
            guard let infos = hb_buffer_get_glyph_infos(buffer, &count),
                  let positions = hb_buffer_get_glyph_positions(buffer, &count)
            else { continue }
            for index in 0..<Int(count) {
                let position = positions[index]
                // Clusters are scalar offsets into the whole text (the context included).
                let cluster = min(max(Int(infos[index].cluster), run.start), run.end - 1)
                glyphs.append(PlacedGlyph(
                    face: run.face, glyph: infos[index].codepoint,
                    x: pen + Double(position.x_offset) * scale,
                    y: -Double(position.y_offset) * scale,
                    weight: weight, style: styleIndices[cluster]
                ))
                pen += Double(position.x_advance) * scale
            }
        }
        return ShapedLine(
            glyphs: glyphs, width: pen, missingCharacters: missing, font: font, styles: styled.styles,
            extraAscent: extraAscent, extraDescent: extraDescent
        )
    }

    // MARK: - Direction

    /// Right-to-left (true) or left-to-right for each scalar. Strong letters keep their
    /// direction; digits run left-to-right; neutrals (spaces, punctuation) between two runs
    /// of the same direction take it, otherwise the paragraph direction.
    static func resolveDirections(_ scalars: [Unicode.Scalar], rightToLeft: Bool) -> [Bool] {
        let strong: [Bool?] = scalars.map(strongDirection)
        var result = [Bool](repeating: rightToLeft, count: scalars.count)
        var index = 0
        while index < scalars.count {
            if let direction = strong[index] {
                result[index] = direction
                index += 1
                continue
            }
            // A run of neutrals: look at the strong directions around it.
            var end = index
            while end < scalars.count && strong[end] == nil { end += 1 }
            let before = index > 0 ? result[index - 1] : rightToLeft
            let after = end < scalars.count ? strong[end]! : rightToLeft
            let direction = before == after ? before : rightToLeft
            for position in index..<end { result[position] = direction }
            index = end
        }
        // Combining marks follow their base character.
        for position in scalars.indices.dropFirst() where isMark(scalars[position]) {
            result[position] = result[position - 1]
        }
        return result
    }

    private static func strongDirection(_ scalar: Unicode.Scalar) -> Bool? {
        let value = scalar.value
        // Arabic-Indic digits read left-to-right like other numbers.
        if (0x0660...0x0669).contains(value) || (0x06F0...0x06F9).contains(value) { return false }
        // The Arabic decimal and thousands separators (٫ ٬) are number separators, not letters:
        // neutral, so between two digits they join the number ("٤٫٨" stays one run).
        if value == 0x066B || value == 0x066C { return nil }
        if (0x0590...0x08FF).contains(value) || (0xFB1D...0xFDFF).contains(value) || (0xFE70...0xFEFF).contains(value)
            || (0x10800...0x10FFF).contains(value) || (0x1E800...0x1EFFF).contains(value) {
            return isMark(scalar) ? nil : true
        }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber, .letterNumber:
            return false
        default:
            return nil
        }
    }

    static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark, .format: return true
        default: return scalar.properties.isVariationSelector
        }
    }

    // MARK: - Font fallback

    /// Index of the font used for each scalar. The font is chosen per character (grapheme
    /// cluster), so sequences such as 👋🏽, 👨‍👩‍👧, 🇹🇷 or 1️⃣ stay together: the first font that has
    /// every scalar of the character. Characters meant to look like emoji try the color
    /// fonts first. Spaces and controls stay with the previous character's font when it has them.
    ///
    /// `wanted` is the face each scalar's style asks for (0, or a named font). It is tried
    /// first, then the main font and the fallbacks.
    private static func chooseFaces(_ text: String, wanted: [Int], font: Font, missing: inout Set<Character>) -> [Int] {
        func orders(for face: Int) -> (text: [Int], emoji: [Int]) {
            let defaults = Array(0..<font.provider.defaultFaceCount)
            let text = face == 0 ? defaults : [face] + defaults
            let color = text.filter { font.provider.faces[$0].hasColorGlyphs }
            return (text, color + text.filter { !color.contains($0) })
        }
        var current = wanted.first ?? 0
        var (textOrder, emojiOrder) = orders(for: current)
        var result: [Int] = []
        result.reserveCapacity(wanted.count)
        var previous = current
        for character in text {
            if result.count < wanted.count, wanted[result.count] != current {
                // Another font starts here: its spaces don't belong to the font before it.
                current = wanted[result.count]
                (textOrder, emojiOrder) = orders(for: current)
                previous = current
            }
            let scalars = Array(character.unicodeScalars)
            // Joiners and variation selectors are handled by the font's substitutions.
            let needed = scalars.filter { !isIgnorableInCluster($0) }
            let chosen: Int
            if scalars.count == 1, let scalar = scalars.first, scalar.properties.isWhitespace || scalar.value < 0x20 {
                // Spaces belong to the text around them. After an emoji, go back to the text
                // fonts: a color font's space is usually as wide as an emoji.
                if scalar.value < 0x20 || (!font.provider.faces[previous].hasColorGlyphs && font.instance(previous).hasGlyph(for: scalar)) {
                    chosen = previous
                } else {
                    chosen = textOrder.first { !font.provider.faces[$0].hasColorGlyphs && font.instance($0).hasGlyph(for: scalar) } ?? previous
                }
            } else if needed.isEmpty {
                chosen = previous
            } else {
                let order = prefersEmoji(scalars) ? emojiOrder : textOrder
                if let face = order.first(where: { face in needed.allSatisfy { font.instance(face).hasGlyph(for: $0) } }) {
                    chosen = face
                } else {
                    // No font has all of it: the one that has the most, drawn with missing-glyph boxes.
                    let covered = order.map { face in needed.filter { font.instance(face).hasGlyph(for: $0) }.count }
                    let best = covered.max() ?? 0
                    chosen = best > 0 ? order[covered.firstIndex(of: best)!] : previous
                    if !character.isWhitespace { missing.insert(character) }
                }
            }
            result.append(contentsOf: repeatElement(chosen, count: scalars.count))
            previous = chosen
        }
        return result
    }

    /// Zero-width joiners and variation selectors inside a character.
    private static func isIgnorableInCluster(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value == 0x200D || scalar.value == 0x200C || scalar.properties.isVariationSelector
    }

    /// Whether a character should be drawn as a (color) emoji: emoji presentation by default,
    /// or asked for with U+FE0F, a keycap, a skin tone, a ZWJ sequence or a flag. U+FE0E asks
    /// for text presentation.
    static func prefersEmoji(_ scalars: [Unicode.Scalar]) -> Bool {
        if scalars.contains(where: { $0.value == 0xFE0E }) { return false }
        guard let first = scalars.first else { return false }
        if first.properties.isEmojiPresentation || (0x1F1E6...0x1F1FF).contains(first.value) { return true }
        return scalars.contains { scalar in
            scalar.value == 0xFE0F || scalar.value == 0x20E3 || scalar.value == 0x200D
                || (0x1F3FB...0x1F3FF).contains(scalar.value) || (0xE0020...0xE007F).contains(scalar.value)
        }
    }
}

/// Where lines may break: after spaces, and between CJK characters (except before
/// closing and after opening punctuation). Words are never broken here.
enum LineBreaks {
    /// Character offsets where a new line may start (0 < offset < count).
    static func opportunities(_ characters: [Character]) -> [Int] {
        guard characters.count > 1 else { return [] }
        var result: [Int] = []
        for index in 1..<characters.count {
            let before = characters[index - 1], after = characters[index]
            if after.isWhitespace { continue }
            if before.isWhitespace && !isNoBreakSpace(before) {
                result.append(index)
            } else if (isIdeographic(before) || isIdeographic(after)) && !noBreakBefore.contains(after) && !noBreakAfter.contains(before) {
                result.append(index)
            }
        }
        return result
    }

    /// No-break spaces (U+00A0, U+2007 figure space, U+202F narrow no-break space) keep the
    /// words around them on one line.
    static func isNoBreakSpace(_ character: Character) -> Bool {
        character == "\u{A0}" || character == "\u{2007}" || character == "\u{202F}"
    }

    static func isIdeographic(_ character: Character) -> Bool {
        guard let value = character.unicodeScalars.first?.value else { return false }
        return (0x2E80...0x9FFF).contains(value) || (0xF900...0xFAFF).contains(value) || (0xFF00...0xFFEF).contains(value)
            || (0x20000...0x3FFFF).contains(value)
    }

    private static let noBreakBefore: Set<Character> = Set("、。，．・：；？！ー」』）】〉》〕｝]）!?,.:;…ゝゞヽヾぁぃぅぇぉっゃゅょゎァィゥェォッャュョヮヵヶ")
    private static let noBreakAfter: Set<Character> = Set("「『（【〈《〔｛[（")
}
