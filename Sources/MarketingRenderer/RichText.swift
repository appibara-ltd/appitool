#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// A piece of text with its own look. Every key but `text` is optional and falls back to
/// the slot: the layout's weight, the text color (`--text-color` or picked from the
/// pixels behind the text) and full opacity.
public struct TextSpan: Codable, Equatable, Sendable {
    public var text: String
    /// nil uses the slot's weight from the layout.
    public var weight: FontWeight?
    /// Hex color (`#RRGGBB` or `#RGB`); nil (or empty) uses the slot's text color.
    public var color: String?
    /// 0 (invisible) ... 1 (opaque); nil means 1.
    public var opacity: Double?

    public init(text: String, weight: FontWeight? = nil, color: String? = nil, opacity: Double? = nil) {
        self.text = text
        self.weight = weight
        self.color = color
        self.opacity = opacity
    }

    enum CodingKeys: String, CodingKey { case text, weight, color, opacity }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        text = try container.decode(String.self, forKey: .text)
        weight = try container.decodeIfPresent(FontWeight.self, forKey: .weight)
        let color = try container.decodeIfPresent(String.self, forKey: .color)?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.color = color?.isEmpty == false ? color : nil
        opacity = try container.decodeIfPresent(Double.self, forKey: .opacity)
    }

    /// Writes only the keys that are set.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(text, forKey: .text)
        try container.encodeIfPresent(weight, forKey: .weight)
        try container.encodeIfPresent(color, forKey: .color)
        try container.encodeIfPresent(opacity, forKey: .opacity)
    }

    var isPlain: Bool { weight == nil && color == nil && opacity == nil }
}

/// Text for the header, footer or a tag: a JSON string, or an array of spans that are
/// joined as they are (no spaces are added between them), e.g.
/// `[{"text": "CASE", "weight": "black"}, {"text": "CLOSED", "opacity": 0.7}]`.
public struct RichText: Codable, Equatable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public var spans: [TextSpan]

    public init(spans: [TextSpan]) {
        self.spans = spans
    }

    public init(_ text: String) {
        spans = text.isEmpty ? [] : [TextSpan(text: text)]
    }

    public init(stringLiteral value: String) {
        self.init(value)
    }

    /// The text without styles.
    public var plainText: String { spans.map(\.text).joined() }

    public var description: String { plainText }

    /// Only whitespace (or nothing).
    var isBlank: Bool { plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) {
            self.init(text)
        } else if let spans = try? container.decode([TextSpan].self) {
            self.init(spans: spans)
        } else {
            // Decode again to report the span error (with its key) rather than a generic type mismatch.
            do {
                _ = try container.decode([TextSpan].self)
            } catch let error as DecodingError {
                if case .typeMismatch = error {
                    throw DecodingError.dataCorruptedError(
                        in: container, debugDescription: "expected a string or an array of spans ({\"text\": ...})"
                    )
                }
                throw error
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "expected a string or an array of spans")
        }
    }

    /// Unstyled text is written as a plain string; styled text as its spans.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        if spans.allSatisfy(\.isPlain) {
            try container.encode(plainText)
        } else {
            try container.encode(spans)
        }
    }

    /// Checks span colors and opacities; `field` names the JSON key in errors.
    func validate(field: String) throws {
        for (index, span) in spans.enumerated() {
            let name = spans.count == 1 && span.isPlain ? field : "\(field)[\(index)]"
            if let opacity = span.opacity, !(0...1).contains(opacity) {
                throw MarketingRenderError.invalidContent("\(name).opacity must be between 0 and 1, got \(opacity)")
            }
            if let color = span.color {
                do {
                    _ = try RGBColor(hex: color)
                } catch {
                    throw MarketingRenderError.invalidContent("\(name).color \"\(color)\" is not a valid color. Use #RRGGBB or #RGB.")
                }
            }
        }
    }
}

// MARK: - Styled characters (layout)

/// How a run of characters is drawn. `color` nil uses the slot's text color.
struct TextStyle: Equatable {
    var weight: FontWeight
    var color: RGBColor?
    var opacity: Double

    /// The style of each span, with the slot's weight for spans that don't set one.
    static func styles(of text: RichText, weight: FontWeight) -> [TextStyle] {
        text.spans.map { span in
            TextStyle(
                weight: span.weight ?? weight,
                color: span.color.flatMap { try? RGBColor(hex: $0) },
                opacity: span.opacity ?? 1
            )
        }
    }
}

/// Characters with a style index each (into `styles`): what line breaking and shaping
/// work on, so a style can change in the middle of a word.
struct StyledText {
    var characters: [Character]
    var styleIndices: [Int]
    let styles: [TextStyle]

    init(characters: [Character], styleIndices: [Int], styles: [TextStyle]) {
        self.characters = characters
        self.styleIndices = styleIndices
        self.styles = styles
    }

    /// One style for the whole text.
    init(_ text: String, style: TextStyle) {
        characters = Array(text)
        styleIndices = Array(repeating: 0, count: characters.count)
        styles = [style]
    }

    init(_ text: RichText, weight: FontWeight) {
        var characters: [Character] = []
        var indices: [Int] = []
        // Characters are collected from the joined text, so a character made of scalars
        // from two spans (e.g. a combining mark at the start of a span) stays whole; it
        // takes the style of the span its first scalar is in.
        var spanEnds: [Int] = []
        var scalarCount = 0
        for span in text.spans {
            scalarCount += span.text.unicodeScalars.count
            spanEnds.append(scalarCount)
        }
        var scalarOffset = 0
        var span = 0
        for character in text.plainText {
            while span < spanEnds.count - 1 && scalarOffset >= spanEnds[span] { span += 1 }
            characters.append(character)
            indices.append(span)
            scalarOffset += character.unicodeScalars.count
        }
        self.init(characters: characters, styleIndices: indices, styles: TextStyle.styles(of: text, weight: weight))
    }

    var count: Int { characters.count }
    var isEmpty: Bool { characters.isEmpty }
    var string: String { String(characters) }

    subscript(range: Range<Int>) -> StyledText {
        StyledText(characters: Array(characters[range]), styleIndices: Array(styleIndices[range]), styles: styles)
    }

    /// Without leading and trailing whitespace (and newlines, when `newlines` is true).
    func trimmed(newlines: Bool = false) -> StyledText {
        func isTrimmed(_ character: Character) -> Bool {
            newlines ? character.isWhitespace : (character.isWhitespace && !character.isNewline)
        }
        var start = 0, end = characters.count
        while start < end && isTrimmed(characters[start]) { start += 1 }
        while end > start && isTrimmed(characters[end - 1]) { end -= 1 }
        return self[start..<end]
    }

    /// Splits at every `\n` (empty pieces kept).
    func paragraphs() -> [StyledText] {
        var result: [StyledText] = []
        var start = 0
        for (index, character) in characters.enumerated() where character == "\n" || character == "\r\n" {
            result.append(self[start..<index])
            start = index + 1
        }
        result.append(self[start..<characters.count])
        return result
    }

    /// Words separated by whitespace (no-break spaces join words, see `LineBreaks`).
    func words() -> [StyledText] {
        var result: [StyledText] = []
        var start: Int?
        for index in 0...characters.count {
            let isSpace = index == characters.count
                || (characters[index].isWhitespace && !LineBreaks.isNoBreakSpace(characters[index]))
            if isSpace, let begin = start {
                result.append(self[begin..<index])
                start = nil
            } else if !isSpace, start == nil {
                start = index
            }
        }
        return result
    }

    /// The pieces joined with `separator` between them, in the style of the character before it.
    static func joined(_ pieces: [StyledText], separator: Character, styles: [TextStyle]) -> StyledText {
        var characters: [Character] = []
        var indices: [Int] = []
        for (index, piece) in pieces.enumerated() {
            if index > 0 {
                characters.append(separator)
                indices.append(indices.last ?? piece.styleIndices.first ?? 0)
            }
            characters += piece.characters
            indices += piece.styleIndices
        }
        return StyledText(characters: characters, styleIndices: indices, styles: styles)
    }

    /// This text followed by `suffix` in the style of the last character.
    func appending(_ suffix: String) -> StyledText {
        let style = styleIndices.last ?? 0
        let added = Array(suffix)
        return StyledText(
            characters: characters + added, styleIndices: styleIndices + Array(repeating: style, count: added.count), styles: styles
        )
    }

    /// The style index of each Unicode scalar, for shaping.
    var scalarStyleIndices: [Int] {
        var result: [Int] = []
        for (character, style) in zip(characters, styleIndices) {
            result.append(contentsOf: repeatElement(style, count: character.unicodeScalars.count))
        }
        return result
    }

    /// The distinct weights used.
    var weights: [FontWeight] {
        var seen: [FontWeight] = []
        for index in Set(styleIndices).sorted() where !seen.contains(styles[index].weight) { seen.append(styles[index].weight) }
        return seen
    }
}
