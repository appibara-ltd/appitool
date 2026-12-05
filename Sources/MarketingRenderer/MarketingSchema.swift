#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// A field reference for the layout and content JSON: every key path with its JSON type
/// and the rules the renderer applies. `MarketingRendererTests` checks that these paths
/// match the keys the models encode, so the reference can't drift from the decoders.
public struct MarketingSchemaField: Equatable, Sendable {
    /// Dotted key path; `[]` marks array items (e.g. `images[].path`).
    public let path: String
    /// JSON type: `integer`, `number`, `string`, `object`, `array`, or `enum` values.
    public let type: String
    public let description: String

    public init(_ path: String, _ type: String, _ description: String) {
        self.path = path
        self.type = type
        self.description = description
    }
}

public enum MarketingSchema {
    /// The JSON file a reference describes.
    public enum Document: String, CaseIterable, Sendable {
        case layout, content
    }

    public static func fields(for document: Document) -> [MarketingSchemaField] {
        switch document {
        case .layout: return layoutFields
        case .content: return contentFields
        }
    }

    /// One-paragraph rules that apply to every field of the document.
    public static func summary(for document: Document) -> String {
        switch document {
        case .layout:
            return """
            Layout JSON: where everything goes. Every key is required. Keys are snake_case. \
            Positions and sizes are pixels on the reference canvas; x and widths scale with the \
            output width, y and heights with the output height, font sizes, gaps and image widths \
            with the smaller factor. Draw order: background, images, then header, tags and footer.
            """
        case .content:
            return """
            Content JSON: what goes on one image. Every key is required, even when empty ("" or []); \
            an empty value leaves its slot blank. Keys are snake_case. Image sources may be an \
            http(s) URL, a file path (relative to the content file's folder), a file:// URL, a data: \
            URL or base64; PNG or JPEG, at most \(RenderLimits.maxImagePixels / 1_000_000) megapixels.
            """
        }
    }

    /// The reference as aligned plain text: summary, then one line per field.
    public static func reference(for document: Document) -> String {
        let fields = fields(for: document)
        let pathWidth = fields.map(\.path.count).max() ?? 0
        let typeWidth = fields.map(\.type.count).max() ?? 0
        var lines = [summary(for: document), ""]
        for field in fields {
            let path = padded(field.path, to: pathWidth)
            let type = padded(field.type, to: typeWidth)
            lines.append("\(path)  \(type)  \(field.description)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// `text` followed by spaces up to `width` characters.
    private static func padded(_ text: String, to width: Int) -> String {
        text + String(repeating: " ", count: max(0, width - text.count))
    }

    // MARK: - Values

    private static func values<T: CaseIterable & RawRepresentable>(_: T.Type) -> String where T.RawValue == String {
        T.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: " | ")
    }

    private static let weights = values(FontWeight.self)
    private static let positions = values(BackgroundPosition.self)
    private static let tagStyles = values(TagStyle.self)
    private static let distributions = values(MarketingLayout.TagSlot.Distribution.self)

    // MARK: - Layout

    private static func frame(_ slot: String) -> [MarketingSchemaField] {
        [
            MarketingSchemaField("\(slot).frame", "object", "Area of the slot; must lie inside the canvas."),
            MarketingSchemaField("\(slot).frame.x", "number", ">= 0. Left edge."),
            MarketingSchemaField("\(slot).frame.y", "number", ">= 0. Top edge."),
            MarketingSchemaField("\(slot).frame.width", "number", "> 0. x + width <= canvas.width."),
            MarketingSchemaField("\(slot).frame.height", "number", "> 0. y + height <= canvas.height."),
        ]
    }

    private static func textSlot(_ slot: String, _ description: String) -> [MarketingSchemaField] {
        [MarketingSchemaField(slot, "object", description)] + frame(slot) + [
            MarketingSchemaField("\(slot).font", "object", "Text shrinks from max_size to min_size to fit; then it is cut with \"…\"."),
            MarketingSchemaField("\(slot).font.max_size", "number", ">= min_size. Starting font size."),
            MarketingSchemaField("\(slot).font.min_size", "number", "> 0. Smallest font size."),
            MarketingSchemaField("\(slot).font.weight", "enum", weights),
            MarketingSchemaField("\(slot).line_height", "number", "> 0. Distance between baselines as a multiple of the font size."),
            MarketingSchemaField("\(slot).max_lines", "integer", ">= 1. Maximum lines."),
        ]
    }

    private static let layoutFields: [MarketingSchemaField] =
        [
            MarketingSchemaField("version", "integer", "Must be \(MarketingLayout.currentVersion)."),
            MarketingSchemaField("canvas", "object", "Reference canvas all other values are measured on."),
            MarketingSchemaField("canvas.width", "number", "> 0."),
            MarketingSchemaField("canvas.height", "number", "> 0."),
        ]
        + textSlot("header", "Headline slot.")
        + [MarketingSchemaField("tags", "object", "Tag row: tags are drawn on one line, vertically centered; tags that don't fit are dropped.")]
        + frame("tags")
        + [
            MarketingSchemaField("tags.font", "object", "Tag text font."),
            MarketingSchemaField("tags.font.size", "number", "> 0. Shrinks per tag when its lines don't fit the frame height."),
            MarketingSchemaField("tags.font.weight", "enum", weights),
            MarketingSchemaField("tags.style", "enum", "\(tagStyles). Default for tags whose style is \"\"."),
            MarketingSchemaField("tags.max_lines", "integer", ">= 1. Default lines per tag for tags whose max_lines is 0."),
            MarketingSchemaField("tags.min_gap", "number", ">= 0. Minimum gap between tags."),
            MarketingSchemaField("tags.distribution", "enum", "\(distributions). space_between: edge to edge with equal gaps; leading: packed from the start edge."),
            MarketingSchemaField("images", "array", "Image slots (may be empty). Content images[i] goes into images[i]; later slots draw over earlier ones."),
            MarketingSchemaField("images[].width", "number", "> 0. Screenshot width (with a bezel, the screen area's width); height follows the aspect ratio."),
            MarketingSchemaField("images[].anchor", "enum", "\(positions). Point of the image placed at (x, y); must not be empty."),
            MarketingSchemaField("images[].x", "number", "0...canvas.width."),
            MarketingSchemaField("images[].y", "number", "0...canvas.height."),
            MarketingSchemaField("images[].rotation", "object", "Turns screenshot and bezel together, after position and offsets."),
            MarketingSchemaField("images[].rotation.anchor", "enum", "\(positions). Pivot on the device's bounds; must not be empty."),
            MarketingSchemaField("images[].rotation.degree", "integer", "-360...360. Positive turns clockwise, 0 not at all."),
        ]
        + textSlot("footer", "Secondary text slot.")

    // MARK: - Content

    private static let contentFields: [MarketingSchemaField] = [
        MarketingSchemaField("width", "integer", "\(RenderLimits.minDimension)...\(RenderLimits.maxDimension). Output width in pixels."),
        MarketingSchemaField("height", "integer", "\(RenderLimits.minDimension)...\(RenderLimits.maxDimension). Output height in pixels."),
        MarketingSchemaField("header", "string", "Headline. \"\" leaves the header slot blank."),
        MarketingSchemaField("images", "array", "Screenshots; images[i] goes into the layout's images[i] slot. Extra images are not drawn (warning)."),
        MarketingSchemaField("images[].path", "string", "Image source. \"\" leaves the slot blank (no bezel either)."),
        MarketingSchemaField("images[].offset_x", "number", "Shift in output pixels from the layout position; positive moves right."),
        MarketingSchemaField("images[].offset_y", "number", "Shift in output pixels from the layout position; positive moves down."),
        MarketingSchemaField("images[].opacity", "number", "0...1. With a bezel, screenshot and frame fade together."),
        MarketingSchemaField("footer", "string", "Secondary text. \"\" leaves the footer slot blank."),
        MarketingSchemaField("tags", "array", "Short labels on one row; tags that don't fit are dropped (warning)."),
        MarketingSchemaField("tags[].text", "string", "Label; \\n forces a line break. Empty tags are skipped."),
        MarketingSchemaField("tags[].style", "enum", "\(tagStyles) | \"\". \"\" uses the layout's tags.style."),
        MarketingSchemaField("tags[].max_lines", "integer", ">= 0. Lines inside the tag, balanced; 0 uses the layout's tags.max_lines."),
        MarketingSchemaField("bg_color", "string", "#RRGGBB or #RGB. \"\" means white. Drawn first."),
        MarketingSchemaField("bg_image", "object", "Background image, drawn over bg_color at its own pixel size (scaled up only to cover the canvas)."),
        MarketingSchemaField("bg_image.path", "string", "Image source. \"\" means no background image."),
        MarketingSchemaField("bg_image.position", "enum", "\(positions) | \"\". That point of the image sits on the same point of the canvas; \"\" means \"top left\"."),
        MarketingSchemaField("bg_image.offset_x", "number", "Shift in output pixels; positive moves right."),
        MarketingSchemaField("bg_image.offset_y", "number", "Shift in output pixels; positive moves down."),
        MarketingSchemaField("bg_image.opacity", "number", "0...1. Blends with bg_color behind it."),
        MarketingSchemaField("bezel", "object", "Phone frame drawn around every screenshot."),
        MarketingSchemaField("bezel.path", "string", "PNG with a transparent screen area at its center. \"\" means no frame."),
        MarketingSchemaField("laurel", "object", "Branch images for tags with the \"laurel\" style; tinted with the tag text color."),
        MarketingSchemaField("laurel.leading", "string", "Image source (PNG with alpha) left of the text. Required when a tag uses \"laurel\"."),
        MarketingSchemaField("laurel.trailing", "string", "Image source (PNG with alpha) right of the text. Required when a tag uses \"laurel\"."),
    ]
}
