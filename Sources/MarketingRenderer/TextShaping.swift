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
}

/// A line of text shaped into positioned glyphs, in visual (left-to-right) order.
struct ShapedLine {
    var glyphs: [PlacedGlyph]
    /// Total advance width.
    var width: Double
    /// Characters none of the fonts has (drawn as the main font's missing-glyph box).
    var missingCharacters: Set<Character>
    let font: Font
}

/// Shapes text with HarfBuzz: splits it into direction runs (simplified bidi) and font
/// runs (main font, then fallbacks), shapes each run and puts them in visual order.
enum TextShaper {
    static func shape(_ text: String, font: Font, rightToLeft: Bool) -> ShapedLine {
        let scalars = Array(text.unicodeScalars)
        guard !scalars.isEmpty else { return ShapedLine(glyphs: [], width: 0, missingCharacters: [], font: font) }

        let directions = resolveDirections(scalars, rightToLeft: rightToLeft)
        var missing = Set<Character>()
        let faces = chooseFaces(text, scalarCount: scalars.count, font: font, missing: &missing)

        // Runs of equal direction and face, grouped into direction segments.
        struct Run { var start: Int; var end: Int; var face: Int }
        var segments: [(rtl: Bool, runs: [Run])] = []
        for index in scalars.indices {
            let rtl = directions[index], face = faces[index]
            if var last = segments.last, last.rtl == rtl {
                if last.runs[last.runs.count - 1].face == face {
                    last.runs[last.runs.count - 1].end = index + 1
                } else {
                    last.runs.append(Run(start: index, end: index + 1, face: face))
                }
                segments[segments.count - 1] = last
            } else {
                segments.append((rtl, [Run(start: index, end: index + 1, face: face)]))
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
        for (run, rtl) in visualRuns {
            let instance = font.instance(run.face)
            let scale = font.scale(run.face)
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
                glyphs.append(PlacedGlyph(
                    face: run.face, glyph: infos[index].codepoint,
                    x: pen + Double(position.x_offset) * scale,
                    y: -Double(position.y_offset) * scale
                ))
                pen += Double(position.x_advance) * scale
            }
        }
        return ShapedLine(glyphs: glyphs, width: pen, missingCharacters: missing, font: font)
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
    private static func chooseFaces(_ text: String, scalarCount: Int, font: Font, missing: inout Set<Character>) -> [Int] {
        let count = font.provider.faces.count
        let colorFaces = (0..<count).filter { font.provider.faces[$0].hasColorGlyphs }
        let textOrder = Array(0..<count)
        let emojiOrder = colorFaces + textOrder.filter { !colorFaces.contains($0) }
        var result: [Int] = []
        result.reserveCapacity(scalarCount)
        var previous = 0
        for character in text {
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
            if before.isWhitespace {
                result.append(index)
            } else if (isIdeographic(before) || isIdeographic(after)) && !noBreakBefore.contains(after) && !noBreakAfter.contains(before) {
                result.append(index)
            }
        }
        return result
    }

    static func isIdeographic(_ character: Character) -> Bool {
        guard let value = character.unicodeScalars.first?.value else { return false }
        return (0x2E80...0x9FFF).contains(value) || (0xF900...0xFAFF).contains(value) || (0xFF00...0xFFEF).contains(value)
            || (0x20000...0x3FFFF).contains(value)
    }

    private static let noBreakBefore: Set<Character> = Set("、。，．・：；？！ー」』）】〉》〕｝]）!?,.:;…ゝゞヽヾぁぃぅぇぉっゃゅょゎァィゥェォッャュョヮヵヶ")
    private static let noBreakAfter: Set<Character> = Set("「『（【〈《〔｛[（")
}
