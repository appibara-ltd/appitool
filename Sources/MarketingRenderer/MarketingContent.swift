#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// What goes on a single marketing image: size, texts, images and colors.
///
/// Only `width` and `height` are required; every other key may be left out and then takes
/// its empty value (`""`, `[]`, an object with empty values). Empty values leave their slot
/// in the layout blank. JSON keys are snake_case (`bg_color`, `bg_image`, `offset_x`, ...).
public struct MarketingContent: Codable, Equatable, Sendable {
    /// Output width in pixels.
    public var width: Int
    /// Output height in pixels.
    public var height: Int
    /// Headline text: a string or styled spans. Empty leaves the header slot blank.
    public var header: RichText
    /// Screenshots. `images[i]` goes into the layout's `images[i]` slot; images beyond the
    /// layout's slots are not drawn (with a warning). An empty list leaves every slot blank.
    public var images: [ScreenshotImage]
    /// Secondary text: a string or styled spans. Empty leaves the footer slot blank.
    public var footer: RichText
    /// Short labels drawn side by side on one row. Tags that don't fit are dropped.
    public var tags: [Tag]
    /// Background color as hex (`#RRGGBB` or `#RGB`). Empty means white.
    /// Drawn behind `bgImage`; visible wherever the image doesn't cover the canvas.
    public var bgColor: String
    /// Optional gradient over `bgColor`, below or above `bgImage`. No stops means none.
    public var bgGradient: BackgroundGradient
    /// Optional background image, drawn over `bgColor`. Empty `path` means no image.
    public var bgImage: BackgroundImage
    /// Optional phone frame drawn around the screenshot, above it and below the texts.
    /// Empty `path` means no frame.
    public var bezel: PhoneBezel
    /// Laurel branch images used by tags with the `laurel` style.
    public var laurel: LaurelImages

    enum CodingKeys: String, CodingKey {
        case width, height, header, images, footer, tags
        case bgColor = "bg_color"
        case bgGradient = "bg_gradient"
        case bgImage = "bg_image"
        case bezel, laurel
    }

    public init(
        width: Int = 0,
        height: Int = 0,
        header: RichText = "",
        images: [ScreenshotImage] = [],
        footer: RichText = "",
        tags: [Tag] = [],
        bgColor: String = "",
        bgGradient: BackgroundGradient = BackgroundGradient(),
        bgImage: BackgroundImage = BackgroundImage(),
        bezel: PhoneBezel = PhoneBezel(),
        laurel: LaurelImages = LaurelImages()
    ) {
        self.width = width
        self.height = height
        self.header = header
        self.images = images
        self.footer = footer
        self.tags = tags
        self.bgColor = bgColor
        self.bgGradient = bgGradient
        self.bgImage = bgImage
        self.bezel = bezel
        self.laurel = laurel
    }

    /// Only `width` and `height` are required; missing keys take their empty values.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        width = try container.decode(Int.self, forKey: .width)
        height = try container.decode(Int.self, forKey: .height)
        header = try container.decodeIfPresent(RichText.self, forKey: .header) ?? ""
        images = try container.decodeIfPresent([ScreenshotImage].self, forKey: .images) ?? []
        footer = try container.decodeIfPresent(RichText.self, forKey: .footer) ?? ""
        tags = try container.decodeIfPresent([Tag].self, forKey: .tags) ?? []
        bgColor = try container.decodeIfPresent(String.self, forKey: .bgColor) ?? ""
        bgGradient = try container.decodeIfPresent(BackgroundGradient.self, forKey: .bgGradient) ?? BackgroundGradient()
        bgImage = try container.decodeIfPresent(BackgroundImage.self, forKey: .bgImage) ?? BackgroundImage()
        bezel = try container.decodeIfPresent(PhoneBezel.self, forKey: .bezel) ?? PhoneBezel()
        laurel = try container.decodeIfPresent(LaurelImages.self, forKey: .laurel) ?? LaurelImages()
    }

    /// An empty content with every key present, as a starting point for customers.
    public static let emptyTemplate = MarketingContent()

    /// Decodes content from JSON, turning decoding errors into readable messages.
    public static func decode(from data: Data) throws -> MarketingContent {
        do {
            return try JSONDecoder().decode(MarketingContent.self, from: data)
        } catch let error as DecodingError {
            throw MarketingRenderError.invalidContent(readableMessage(for: error))
        }
    }

    /// Pretty-printed JSON with keys in the documented order.
    public func encodedJSON() throws -> Data {
        try OrderedJSON.encode(self, keyOrder: [
            "width", "height", "header", "images", "footer", "tags", "bg_color", "bg_gradient", "bg_image", "bezel", "laurel",
            "text", "font", "scale", "weight", "color", "style", "max_lines", "path", "bezel", "corner_radius", "position", "offset_x", "offset_y",
            "opacity", "leading", "trailing",
        ], overrides: [
            "images": ["path", "offset_x", "offset_y", "opacity", "bezel", "corner_radius", "screen_anchor"],
            "bg_gradient": ["type", "angle", "center_x", "center_y", "radius", "stops", "color", "position", "opacity", "layer"],
        ])
    }
}

/// A linear or radial color gradient filling the canvas, drawn over `bg_color` and below
/// (or above) `bg_image`. Stops are interpolated like CSS gradients (premultiplied sRGB).
public struct BackgroundGradient: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// Along a line through the canvas center at `angle`.
        case linear
        /// Outward from (`center_x`, `center_y`) to `radius`.
        case radial
    }

    /// Where the gradient goes relative to the background image.
    public enum Layer: String, Codable, CaseIterable, Sendable {
        /// Over `bg_color`, under `bg_image`.
        case belowImage = "below_image"
        /// Over `bg_image` (e.g. a scrim behind the texts), under the screenshots.
        case aboveImage = "above_image"
    }

    /// One color of the gradient.
    public struct Stop: Codable, Equatable, Sendable {
        /// Hex color (`#RRGGBB` or `#RGB`).
        public var color: String
        /// 0 (gradient start) ... 1 (end). Stops must be in ascending order.
        public var position: Double
        /// 0 (transparent) ... 1 (opaque).
        public var opacity: Double

        enum CodingKeys: String, CodingKey { case color, position, opacity }

        public init(color: String, position: Double, opacity: Double = 1) {
            self.color = color
            self.position = position
            self.opacity = opacity
        }

        /// `color` and `position` are required; `opacity` defaults to 1.
        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            color = try container.decode(String.self, forKey: .color)
            position = try container.decode(Double.self, forKey: .position)
            opacity = try container.decodeIfPresent(Double.self, forKey: .opacity) ?? 1
        }
    }

    public var type: Kind
    /// Linear only: direction in degrees as in CSS (0 up, 90 right, 180 down).
    public var angle: Double
    /// Radial only: center as a fraction of the canvas width (0 left ... 1 right).
    public var centerX: Double
    /// Radial only: center as a fraction of the canvas height (0 top ... 1 bottom).
    public var centerY: Double
    /// Radial only: radius as a fraction of the canvas diagonal.
    public var radius: Double
    /// Colors along the gradient; empty means no gradient, otherwise at least 2.
    public var stops: [Stop]
    /// 0 ... 1, multiplied with every stop's opacity.
    public var opacity: Double
    public var layer: Layer

    enum CodingKeys: String, CodingKey {
        case type, angle, radius, stops, opacity, layer
        case centerX = "center_x"
        case centerY = "center_y"
    }

    public init(
        type: Kind = .linear, angle: Double = 180, centerX: Double = 0.5, centerY: Double = 0.5, radius: Double = 0.5,
        stops: [Stop] = [], opacity: Double = 1, layer: Layer = .belowImage
    ) {
        self.type = type
        self.angle = angle
        self.centerX = centerX
        self.centerY = centerY
        self.radius = radius
        self.stops = stops
        self.opacity = opacity
        self.layer = layer
    }

    /// Every key is optional: linear, top to bottom, centered, no stops, opaque, below the image.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decodeIfPresent(Kind.self, forKey: .type) ?? .linear
        angle = try container.decodeIfPresent(Double.self, forKey: .angle) ?? 180
        centerX = try container.decodeIfPresent(Double.self, forKey: .centerX) ?? 0.5
        centerY = try container.decodeIfPresent(Double.self, forKey: .centerY) ?? 0.5
        radius = try container.decodeIfPresent(Double.self, forKey: .radius) ?? 0.5
        stops = try container.decodeIfPresent([Stop].self, forKey: .stops) ?? []
        opacity = try container.decodeIfPresent(Double.self, forKey: .opacity) ?? 1
        layer = try container.decodeIfPresent(Layer.self, forKey: .layer) ?? .belowImage
    }
}

/// A background image drawn at its own pixel size (never scaled), so a large image is
/// cropped to the canvas. `position` picks the anchor point: that point of the image is
/// placed on the same point of the canvas (e.g. `top left` → image's top-left corner on
/// the canvas's top-left corner). The image is then shifted by the offsets and drawn with
/// `opacity` over `bg_color`, so the two blend.
public struct BackgroundImage: Codable, Equatable, Sendable {
    /// Image source: http(s) URL, `file://` URL, file path, `data:` URL or raw base64. Empty means no image.
    public var path: String
    public var position: BackgroundPosition
    /// Shift in output pixels. Positive moves the image right, regardless of `position`.
    public var offsetX: Double
    /// Shift in output pixels. Positive moves the image down, regardless of `position`.
    public var offsetY: Double
    /// 0 (invisible, only `bg_color` shows) ... 1 (fully opaque). In between, the image
    /// blends with `bg_color` behind it.
    public var opacity: Double

    enum CodingKeys: String, CodingKey {
        case path, position, opacity
        case offsetX = "offset_x"
        case offsetY = "offset_y"
    }

    public init(path: String = "", position: BackgroundPosition = .topLeft, offsetX: Double = 0, offsetY: Double = 0, opacity: Double = 1) {
        self.path = path
        self.position = position
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.opacity = opacity
    }

    /// Every key is optional: no image, `top left`, no offsets, opaque.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try container.decodeIfPresent(String.self, forKey: .path) ?? ""
        position = try container.decodeIfPresent(BackgroundPosition.self, forKey: .position) ?? .topLeft
        offsetX = try container.decodeIfPresent(Double.self, forKey: .offsetX) ?? 0
        offsetY = try container.decodeIfPresent(Double.self, forKey: .offsetY) ?? 0
        opacity = try container.decodeIfPresent(Double.self, forKey: .opacity) ?? 1
    }
}

/// One screenshot, placed in the layout's image slot with the same index.
public struct ScreenshotImage: Codable, Equatable, Sendable {
    /// The value of `bezel` that draws this image without a frame, whatever the content's `bezel`.
    public static let noBezel = "none"

    /// Image source: http(s) URL, `file://` URL, file path, `data:` URL or raw base64.
    /// Empty leaves the slot blank (no bezel either).
    public var path: String
    /// Shift in output pixels from the layout's position. Positive moves the image right.
    public var offsetX: Double
    /// Shift in output pixels from the layout's position. Positive moves the image down.
    public var offsetY: Double
    /// 0 (invisible) ... 1 (opaque). With a bezel, screenshot and frame fade together.
    public var opacity: Double
    /// Frame for this image only: empty uses the content's `bezel`, `none` draws no frame,
    /// anything else is a frame source (same sources as `path`).
    public var bezel: String
    /// Rounds the corners of a frameless screenshot (output pixels). Ignored with a frame,
    /// whose screen area already gives the shape.
    public var cornerRadius: Double
    /// With a frame, the screenshot covers the frame's screen area and the rest is cut off:
    /// this point of the screenshot stays on the same point of the screen area (e.g. `top
    /// center` keeps the top and cuts the bottom). Ignored without a frame.
    public var screenAnchor: BackgroundPosition

    enum CodingKeys: String, CodingKey {
        case path, opacity, bezel
        case offsetX = "offset_x"
        case offsetY = "offset_y"
        case cornerRadius = "corner_radius"
        case screenAnchor = "screen_anchor"
    }

    public init(
        path: String = "", offsetX: Double = 0, offsetY: Double = 0, opacity: Double = 1, bezel: String = "", cornerRadius: Double = 0,
        screenAnchor: BackgroundPosition = .center
    ) {
        self.path = path
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.opacity = opacity
        self.bezel = bezel
        self.cornerRadius = cornerRadius
        self.screenAnchor = screenAnchor
    }

    /// Only `path` is required: no offsets, opaque, the content's bezel, square corners,
    /// centered on the screen area (`screen_anchor` "" also means `center`).
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try container.decode(String.self, forKey: .path)
        offsetX = try container.decodeIfPresent(Double.self, forKey: .offsetX) ?? 0
        offsetY = try container.decodeIfPresent(Double.self, forKey: .offsetY) ?? 0
        opacity = try container.decodeIfPresent(Double.self, forKey: .opacity) ?? 1
        bezel = try container.decodeIfPresent(String.self, forKey: .bezel) ?? ""
        cornerRadius = try container.decodeIfPresent(Double.self, forKey: .cornerRadius) ?? 0
        let anchor = try container.decodeIfPresent(String.self, forKey: .screenAnchor) ?? ""
        screenAnchor = anchor.trimmingCharacters(in: .whitespaces).isEmpty
            ? .center : try container.decode(BackgroundPosition.self, forKey: .screenAnchor)
    }

    /// The frame source this image uses: its own, the content's, or nil for none.
    func bezelSource(default contentBezel: String) -> String? {
        let own = bezel.trimmingCharacters(in: .whitespacesAndNewlines)
        if own.lowercased() == Self.noBezel { return nil }
        let source = own.isEmpty ? contentBezel.trimmingCharacters(in: .whitespacesAndNewlines) : own
        return source.isEmpty ? nil : source
    }
}

/// A phone frame PNG with a transparent screen area in the middle (e.g. an iPhone bezel).
/// Seen at an angle, it has the corners of its screen in a text chunk (`BezelScreen`).
///
/// The screen area is found from the PNG's alpha channel: the transparent region around
/// the image center, enclosed by the frame. The frame is scaled so that this area is as
/// wide as the layout's image slot and centered on it. The screenshot is scaled (aspect
/// ratio kept) to cover the whole screen area and clipped to its exact shape, so nothing
/// of it is drawn under the frame.
public struct PhoneBezel: Codable, Equatable, Sendable {
    /// Frame source: http(s) URL, `file://` URL, file path, `data:` URL or raw base64. Empty means no frame.
    public var path: String

    public init(path: String = "") {
        self.path = path
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try container.decodeIfPresent(String.self, forKey: .path) ?? ""
    }

    enum CodingKeys: String, CodingKey { case path }
}

/// One tag. Only `text` is required; missing or empty values fall back to the layout's defaults.
public struct Tag: Codable, Equatable, Sendable {
    /// The label: a string or styled spans. A `\n` forces a line break inside the tag.
    /// The first span's color and opacity also tint the laurels.
    public var text: RichText
    /// `laurel` wraps the text in laurel branches, `plain` draws text only.
    /// nil (`""` in JSON) uses the layout's default.
    public var style: TagStyle?
    /// Maximum lines of text inside the tag; the text is split into balanced lines so the
    /// tag stays as narrow as possible. 0 uses the layout's default.
    public var maxLines: Int

    enum CodingKeys: String, CodingKey {
        case text, style
        case maxLines = "max_lines"
    }

    public init(text: RichText, style: TagStyle? = nil, maxLines: Int = 0) {
        self.text = text
        self.style = style
        self.maxLines = maxLines
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        text = try container.decode(RichText.self, forKey: .text)
        let rawStyle = (try container.decodeIfPresent(String.self, forKey: .style) ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        if rawStyle.isEmpty {
            style = nil
        } else if let parsed = TagStyle(rawValue: rawStyle) {
            style = parsed
        } else {
            throw DecodingError.dataCorruptedError(
                forKey: .style, in: container,
                debugDescription: "\"\(rawStyle)\" is not a valid tag style. Use \"laurel\", \"plain\" or \"\" for the layout default."
            )
        }
        maxLines = try container.decodeIfPresent(Int.self, forKey: .maxLines) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(text, forKey: .text)
        try container.encode(style?.rawValue ?? "", forKey: .style)
        try container.encode(maxLines, forKey: .maxLines)
    }
}

public enum TagStyle: String, Codable, CaseIterable, Sendable {
    /// Text only.
    case plain
    /// Text between a leading and a trailing laurel branch.
    case laurel
}

/// Left and right laurel branch images (PNG with alpha). They are tinted with the tag's
/// text color and scaled to the tag slot's height, keeping their aspect ratio.
public struct LaurelImages: Codable, Equatable, Sendable {
    /// Branch drawn left of the text. Same sources as `images[].path`. Empty is allowed only if no tag uses `laurel`.
    public var leading: String
    /// Branch drawn right of the text.
    public var trailing: String

    public init(leading: String = "", trailing: String = "") {
        self.leading = leading
        self.trailing = trailing
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        leading = try container.decodeIfPresent(String.self, forKey: .leading) ?? ""
        trailing = try container.decodeIfPresent(String.self, forKey: .trailing) ?? ""
    }

    enum CodingKeys: String, CodingKey { case leading, trailing }
}

/// Anchor point shared by the background image and the canvas.
public enum BackgroundPosition: String, CaseIterable, Sendable, Codable {
    case topLeft = "top left"
    case topCenter = "top center"
    case topRight = "top right"
    case centerLeft = "center left"
    case center = "center"
    case centerRight = "center right"
    case bottomLeft = "bottom left"
    case bottomCenter = "bottom center"
    case bottomRight = "bottom right"

    /// Accepts any letter case and extra spaces. An empty string means `top left`.
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        let normalized = raw.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if normalized.isEmpty {
            self = .topLeft
        } else if let position = BackgroundPosition(rawValue: normalized) {
            self = position
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "\"\(raw)\" is not a valid position. Use one of: \(Self.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", "))."
            )
        }
    }

    /// Horizontal anchor: 0 = left, 0.5 = center, 1 = right.
    var horizontal: Double {
        switch self {
        case .topLeft, .centerLeft, .bottomLeft: return 0
        case .topCenter, .center, .bottomCenter: return 0.5
        case .topRight, .centerRight, .bottomRight: return 1
        }
    }

    /// Vertical anchor: 0 = top, 0.5 = center, 1 = bottom.
    var vertical: Double {
        switch self {
        case .topLeft, .topCenter, .topRight: return 0
        case .centerLeft, .center, .centerRight: return 0.5
        case .bottomLeft, .bottomCenter, .bottomRight: return 1
        }
    }
}
