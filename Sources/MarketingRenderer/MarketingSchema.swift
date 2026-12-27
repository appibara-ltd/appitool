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
        case layout, content, batch
    }

    public static func fields(for document: Document) -> [MarketingSchemaField] {
        switch document {
        case .layout: return layoutFields
        case .content: return contentFields
        case .batch: return batchFields
        }
    }

    /// One-paragraph rules that apply to every field of the document.
    public static func summary(for document: Document) -> String {
        switch document {
        case .layout:
            return """
            Layout JSON: where everything goes. Every key is required except those marked optional. Keys are snake_case. \
            Positions and sizes are pixels on the reference canvas; x and widths scale with the \
            output width, y and heights with the output height, font sizes, gaps and image widths \
            with the smaller factor. Draw order: background, images, then header, tags and footer.
            """
        case .content:
            return """
            Content JSON: what goes on one image. Only width and height are required; a missing key \
            takes its empty value ("", [], or an object of empty values), and an empty value leaves \
            its slot blank. Keys are snake_case. Image sources may be an \
            http(s) URL, a file path (relative to the content file's folder), a file:// URL, a data: \
            URL or base64; PNG or JPEG, at most \(RenderLimits.maxImagePixels / 1_000_000) megapixels.
            """
        case .batch:
            return """
            Batch manifest (marketing batch): renders every slide for every locale and target to \
            <output>/<target path>/<slide name>.jpg (.png with render.format "png"). Content is merged from content, locales.<l>.content, \
            slides[].content, slides[].locales.<l>.content, targets[].content, slides[].targets.<name>.content \
            and slides[].targets.<name>.locales.<l>.content (objects merge, other values replace), plus the target's width and height; render settings merge \
            the same way. A slide's layout for a target is slides[].targets.<name>.layout, else targets[].layout, \
            else slides[].layout. A target with slides renders only those, as 01-<slide name>.jpg and so on. {locale} in any string becomes the locale. Relative paths resolve against the \
            manifest's folder.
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
    private static let gradientTypes = values(BackgroundGradient.Kind.self)
    private static let gradientLayers = values(BackgroundGradient.Layer.self)
    private static let distributions = values(MarketingLayout.TagSlot.Distribution.self)
    private static let alignments = values(TextAlignment.self)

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
            MarketingSchemaField("\(slot).font.name", "string", "Optional. Named font (render.fonts, --named-font) for the whole text. Default: the main font."),
            MarketingSchemaField("\(slot).line_height", "number", "> 0. Distance between baselines as a multiple of the font size."),
            MarketingSchemaField("\(slot).max_lines", "integer", ">= 1. Maximum lines."),
            MarketingSchemaField("\(slot).alignment", "enum", "\(alignments). Optional, default \"leading\". Leading and trailing follow the writing direction (--rtl)."),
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
            MarketingSchemaField("tags.font.name", "string", "Optional. Named font (render.fonts, --named-font) for every tag. Default: the main font."),
            MarketingSchemaField("tags.style", "enum", "\(tagStyles). Default for tags whose style is \"\"."),
            MarketingSchemaField("tags.max_lines", "integer", ">= 1. Default lines per tag for tags whose max_lines is 0."),
            MarketingSchemaField("tags.min_gap", "number", ">= 0. Minimum gap between tags."),
            MarketingSchemaField("tags.distribution", "enum", "\(distributions). space_between: edge to edge with equal gaps; leading: packed from the start edge; center: packed in the middle."),
            MarketingSchemaField("images", "array", "Image slots (may be empty). Content images[i] goes into images[i]; later slots draw over earlier ones."),
            MarketingSchemaField("images[].width", "number", "> 0. Screenshot width (with a bezel, the screen area's width); height follows the aspect ratio."),
            MarketingSchemaField("images[].anchor", "enum", "\(positions). Point of the image placed at (x, y); must not be empty."),
            MarketingSchemaField("images[].x", "number", "0...canvas.width."),
            MarketingSchemaField("images[].y", "number", "0...canvas.height."),
            MarketingSchemaField("images[].rotation", "object", "Turns screenshot and bezel together, after position and offsets."),
            MarketingSchemaField("images[].rotation.anchor", "enum", "\(positions). Pivot on the device's bounds; must not be empty."),
            MarketingSchemaField("images[].rotation.degree", "integer", "-360...360. Positive turns clockwise, 0 not at all."),
            MarketingSchemaField("images[].shadow", "object", "Optional. Drop shadow of the device's shape, drawn just before it; every key is optional."),
            MarketingSchemaField("images[].shadow.color", "string", "#RRGGBB or #RGB. Default \"#000000\"."),
            MarketingSchemaField("images[].shadow.opacity", "number", "0...1, multiplied by the content image's opacity. Default 0 (no shadow)."),
            MarketingSchemaField("images[].shadow.blur", "number", "0...1000. Blur radius as in CSS box-shadow; scales like the image width. Default 0."),
            MarketingSchemaField("images[].shadow.offset_x", "number", "-10000...10000. Positive moves the shadow right; scales like the image width. Default 0."),
            MarketingSchemaField("images[].shadow.offset_y", "number", "-10000...10000. Positive moves the shadow down; scales like the image width. Default 0."),
        ]
        + textSlot("footer", "Secondary text slot.")

    // MARK: - Batch

    private static func renderSettings(_ prefix: String) -> [MarketingSchemaField] {
        [
            MarketingSchemaField("\(prefix)", "object", "Optional render settings; every key is optional."),
            MarketingSchemaField("\(prefix).font", "string", "Font file (path or URL). Default: the system font."),
            MarketingSchemaField("\(prefix).fallback_fonts", "array", "Fonts for characters the main font lacks, tried in order."),
            MarketingSchemaField("\(prefix).fonts", "object", "Font name → font file, for spans (font) and layouts (font.name). Merged name by name. \"main\" is reserved."),
            MarketingSchemaField("\(prefix).text_color", "string", "Hex color for texts without a span color. Default: picked per text."),
            MarketingSchemaField("\(prefix).quality", "number", "JPEG quality 0...1. Default 0.9. Ignored for PNG."),
            MarketingSchemaField("\(prefix).format", "enum", "\"jpeg\" or \"png\". Default \"jpeg\". PNG has no alpha channel unless bg_color has transparency."),
            MarketingSchemaField("\(prefix).rtl", "boolean", "Right-to-left layout. Default false."),
        ]
    }

    private static let batchFields: [MarketingSchemaField] =
        [
            MarketingSchemaField("version", "integer", "\(MarketingBatchManifest.supportedVersions.lowerBound) or \(MarketingBatchManifest.currentVersion). 2 is needed for targets[].slides and slides[].targets.<name>.locales."),
            MarketingSchemaField("output", "string", "Optional. Output folder; default the manifest's folder. -o overrides it."),
        ]
        + renderSettings("render")
        + [
            MarketingSchemaField("content", "object", "Optional. Content keys shared by every image (any content key except width/height)."),
            MarketingSchemaField("locales", "object", "Locale name → entry; at least one. Rendered in name order."),
            MarketingSchemaField("locales.<locale>.render", "object", "Optional render settings for this locale (keys as in render)."),
            MarketingSchemaField("locales.<locale>.content", "object", "Optional content keys for this locale."),
            MarketingSchemaField("targets", "array", "Output sizes; at least one."),
            MarketingSchemaField("targets[].path", "string", "Folder under output, e.g. \"apple/{locale}/iphone-67\"."),
            MarketingSchemaField("targets[].width", "integer", "\(RenderLimits.minDimension)...\(RenderLimits.maxDimension). Output width."),
            MarketingSchemaField("targets[].height", "integer", "\(RenderLimits.minDimension)...\(RenderLimits.maxDimension). Output height."),
            MarketingSchemaField("targets[].name", "string", "Optional, unique. Name used by slides[].targets (e.g. \"ipad\")."),
            MarketingSchemaField("targets[].layout", "string", "Optional. Layout for every slide of this target (e.g. a tablet layout); \"\" keeps each slide's."),
            MarketingSchemaField("targets[].slides", "array", "Optional. Slide names in store order; files are numbered by position (01-<slide name>). [] renders none (warning). Default: every slide, not numbered. Needs version 2."),
        ]
        + renderSettings("targets[].render")
        + [
            MarketingSchemaField("targets[].content", "object", "Optional content keys for this target (e.g. its bezel and screenshots), over the slide's."),
            MarketingSchemaField("slides", "array", "Images per locale and target; at least one."),
            MarketingSchemaField("slides[].name", "string", "Output file name without extension (no slashes), unique, e.g. \"01-hero\". Without a number (\"hero\") when targets have slides."),
            MarketingSchemaField("slides[].layout", "string", "Layout JSON: file path, file:// or http(s) URL."),
        ]
        + renderSettings("slides[].render")
        + [
            MarketingSchemaField("slides[].content", "object", "Optional content keys for this slide."),
            MarketingSchemaField("slides[].locales", "object", "Optional. Locale name → entry for this slide (e.g. its texts)."),
            MarketingSchemaField("slides[].locales.<locale>.render", "object", "Optional render settings."),
            MarketingSchemaField("slides[].locales.<locale>.content", "object", "Optional content keys."),
            MarketingSchemaField("slides[].targets", "object", "Optional. Target name → this slide's settings for that target."),
            MarketingSchemaField("slides[].targets.<name>.layout", "string", "Optional. Layout of this slide for the target; wins over targets[].layout."),
            MarketingSchemaField("slides[].targets.<name>.render", "object", "Optional render settings."),
            MarketingSchemaField("slides[].targets.<name>.content", "object", "Optional content keys; win over targets[].content."),
            MarketingSchemaField("slides[].targets.<name>.locales", "object", "Optional. Locale name → entry for this slide and target (e.g. its own headline). Needs version 2."),
            MarketingSchemaField("slides[].targets.<name>.locales.<locale>.render", "object", "Optional render settings."),
            MarketingSchemaField("slides[].targets.<name>.locales.<locale>.content", "object", "Optional content keys; win over all others."),
        ]

    // MARK: - Content

    private static let contentFields: [MarketingSchemaField] = [
        MarketingSchemaField("width", "integer", "\(RenderLimits.minDimension)...\(RenderLimits.maxDimension). Output width in pixels."),
        MarketingSchemaField("height", "integer", "\(RenderLimits.minDimension)...\(RenderLimits.maxDimension). Output height in pixels."),
        MarketingSchemaField("header", "string | array", "Headline: a string, or spans joined as they are (no added spaces). \"\" leaves the header slot blank."),
        MarketingSchemaField("header[].text", "string", "Span text. footer and tags[].text take the same spans."),
        MarketingSchemaField("header[].weight", "enum", "\(weights). Optional; default the slot's layout weight."),
        MarketingSchemaField("header[].color", "string", "#RRGGBB or #RGB. Optional; default --text-color, else picked from the pixels behind."),
        MarketingSchemaField("header[].opacity", "number", "0...1. Optional; default 1."),
        MarketingSchemaField("header[].font", "string", "Named font (render.fonts, --named-font), or \"main\" for the main font. Optional; default the slot's layout font."),
        MarketingSchemaField("header[].scale", "number", "0.5...3. Size relative to the text around it, on the same baseline. Optional; default 1."),
        MarketingSchemaField("images", "array", "Screenshots; images[i] goes into the layout's images[i] slot. Extra images are not drawn (warning)."),
        MarketingSchemaField("images[].path", "string", "Required. Image source. \"\" leaves the slot blank (no bezel either)."),
        MarketingSchemaField("images[].offset_x", "number", "Shift in output pixels from the layout position; positive moves right."),
        MarketingSchemaField("images[].offset_y", "number", "Shift in output pixels from the layout position; positive moves down."),
        MarketingSchemaField("images[].opacity", "number", "0...1. With a bezel, screenshot and frame fade together. Default 1."),
        MarketingSchemaField("images[].bezel", "string", "Frame for this image: \"\" uses bezel.path, \"none\" draws none, else an image source."),
        MarketingSchemaField("images[].corner_radius", "number", ">= 0. Rounds a frameless screenshot's corners (output pixels). Default 0."),
        MarketingSchemaField("images[].screen_anchor", "string", "With a frame, the screenshot point kept on the same point of the screen area when it's cut off (\"top center\" keeps the top). Same values as bg_image.position. Default \"center\"."),
        MarketingSchemaField("footer", "string | array", "Secondary text: a string or spans (see header[]). \"\" leaves the footer slot blank."),
        MarketingSchemaField("tags", "array", "Short labels on one row; tags that don't fit are dropped (warning)."),
        MarketingSchemaField("tags[].text", "string | array", "Required. Label, a string or spans (see header[]); \\n forces a line break. Empty tags are skipped. The first span's color and opacity also tint the laurels."),
        MarketingSchemaField("tags[].style", "enum", "\(tagStyles) | \"\". \"\" uses the layout's tags.style."),
        MarketingSchemaField("tags[].max_lines", "integer", ">= 0. Lines inside the tag, balanced; 0 uses the layout's tags.max_lines."),
        MarketingSchemaField("bg_color", "string", "#RRGGBB or #RGB; #RRGGBBAA or \"transparent\" for a (partly) transparent background, PNG only. \"\" means white. Drawn first."),
        MarketingSchemaField("bg_gradient", "object", "Optional gradient over bg_color; every key is optional, no stops means none."),
        MarketingSchemaField("bg_gradient.type", "enum", "\(gradientTypes). Default \"linear\"."),
        MarketingSchemaField("bg_gradient.angle", "number", "-360...360. Linear direction as in CSS: 0 up, 90 right, 180 down (default)."),
        MarketingSchemaField("bg_gradient.center_x", "number", "-10...10. Radial center as a fraction of the width (0 left, 1 right). Default 0.5."),
        MarketingSchemaField("bg_gradient.center_y", "number", "-10...10. Radial center as a fraction of the height (0 top, 1 bottom). Default 0.5."),
        MarketingSchemaField("bg_gradient.radius", "number", "> 0, <= 10. Radial radius as a fraction of the canvas diagonal. Default 0.5."),
        MarketingSchemaField("bg_gradient.stops", "array", "Colors along the gradient: none, or 2...\(GradientFill.maxStops) in ascending position order."),
        MarketingSchemaField("bg_gradient.stops[].color", "string", "Required. #RRGGBB or #RGB."),
        MarketingSchemaField("bg_gradient.stops[].position", "number", "Required. 0...1, not smaller than the previous stop's."),
        MarketingSchemaField("bg_gradient.stops[].opacity", "number", "0...1. Default 1."),
        MarketingSchemaField("bg_gradient.opacity", "number", "0...1, multiplied with every stop's opacity. Default 1."),
        MarketingSchemaField("bg_gradient.layer", "enum", "\(gradientLayers). Default \"below_image\" (over bg_color, under bg_image); \"above_image\" draws over bg_image, under the screenshots."),
        MarketingSchemaField("bg_image", "object", "Background image, drawn over bg_color at its own pixel size (scaled up only to cover the canvas)."),
        MarketingSchemaField("bg_image.path", "string", "Image source. \"\" means no background image."),
        MarketingSchemaField("bg_image.position", "enum", "\(positions) | \"\". That point of the image sits on the same point of the canvas; \"\" means \"top left\"."),
        MarketingSchemaField("bg_image.offset_x", "number", "Shift in output pixels; positive moves right."),
        MarketingSchemaField("bg_image.offset_y", "number", "Shift in output pixels; positive moves down."),
        MarketingSchemaField("bg_image.opacity", "number", "0...1. Blends with bg_color behind it."),
        MarketingSchemaField("bezel", "object", "Phone frame drawn around every screenshot (unless images[].bezel says otherwise)."),
        MarketingSchemaField("bezel.path", "string", "PNG with a transparent screen area at its center. \"\" means no frame. For a frame seen at an angle, the PNG has the corners of its screen in its text \"appitool-screen\"."),
        MarketingSchemaField("laurel", "object", "Branch images for tags with the \"laurel\" style; tinted with the tag text color."),
        MarketingSchemaField("laurel.leading", "string", "Image source (PNG with alpha) left of the text. Required when a tag uses \"laurel\"."),
        MarketingSchemaField("laurel.trailing", "string", "Image source (PNG with alpha) right of the text. Required when a tag uses \"laurel\"."),
    ]
}
