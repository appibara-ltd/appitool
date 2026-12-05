#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// What goes on a single marketing image: size, texts, images and colors.
///
/// Every key must be present in the JSON, even when its value is empty
/// (`""`, `[]`). Empty values leave their slot in the layout blank.
/// JSON keys are snake_case (`bg_color`, `bg_image`, `offset_x`, ...).
public struct MarketingContent: Codable, Equatable, Sendable {
    /// Output width in pixels.
    public var width: Int
    /// Output height in pixels.
    public var height: Int
    /// Headline text. Empty leaves the header slot blank.
    public var header: String
    /// Screenshots. `images[i]` goes into the layout's `images[i]` slot; images beyond the
    /// layout's slots are not drawn (with a warning). An empty list leaves every slot blank.
    public var images: [ScreenshotImage]
    /// Secondary text. Empty leaves the footer slot blank.
    public var footer: String
    /// Short labels drawn side by side on one row. Tags that don't fit are dropped.
    public var tags: [Tag]
    /// Background color as hex (`#RRGGBB` or `#RGB`). Empty means white.
    /// Drawn behind `bgImage`; visible wherever the image doesn't cover the canvas.
    public var bgColor: String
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
        case bgImage = "bg_image"
        case bezel, laurel
    }

    public init(
        width: Int = 0,
        height: Int = 0,
        header: String = "",
        images: [ScreenshotImage] = [],
        footer: String = "",
        tags: [Tag] = [],
        bgColor: String = "",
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
        self.bgImage = bgImage
        self.bezel = bezel
        self.laurel = laurel
    }

    /// An empty content with every key present, as a starting point for customers.
    public static let emptyTemplate = MarketingContent()

    /// Decodes content from JSON, turning decoding errors into readable messages.
    public static func decode(from data: Data) throws -> MarketingContent {
        do {
            return try JSONDecoder().decode(MarketingContent.self, from: data)
        } catch let error as DecodingError {
            var message = readableMessage(for: error)
            if case .keyNotFound = error { message += " (all keys must be present, use \"\" or [] for empty values)" }
            throw MarketingRenderError.invalidContent(message)
        }
    }

    /// Pretty-printed JSON with keys in the documented order.
    public func encodedJSON() throws -> Data {
        try OrderedJSON.encode(self, keyOrder: [
            "width", "height", "header", "images", "footer", "tags", "bg_color", "bg_image", "bezel", "laurel",
            "text", "style", "max_lines", "path", "position", "offset_x", "offset_y", "opacity", "leading", "trailing",
        ])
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
}

/// One screenshot, placed in the layout's image slot with the same index.
public struct ScreenshotImage: Codable, Equatable, Sendable {
    /// Image source: http(s) URL, `file://` URL, file path, `data:` URL or raw base64.
    /// Empty leaves the slot blank (no bezel either).
    public var path: String
    /// Shift in output pixels from the layout's position. Positive moves the image right.
    public var offsetX: Double
    /// Shift in output pixels from the layout's position. Positive moves the image down.
    public var offsetY: Double
    /// 0 (invisible) ... 1 (opaque). With a bezel, screenshot and frame fade together.
    public var opacity: Double

    enum CodingKeys: String, CodingKey {
        case path, opacity
        case offsetX = "offset_x"
        case offsetY = "offset_y"
    }

    public init(path: String = "", offsetX: Double = 0, offsetY: Double = 0, opacity: Double = 1) {
        self.path = path
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.opacity = opacity
    }
}

/// A phone frame PNG with a transparent screen area in the middle (e.g. an iPhone bezel).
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
}

/// One tag. All keys are always present; empty values fall back to the layout's defaults.
public struct Tag: Codable, Equatable, Sendable {
    /// The label. A `\n` forces a line break inside the tag.
    public var text: String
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

    public init(text: String, style: TagStyle? = nil, maxLines: Int = 0) {
        self.text = text
        self.style = style
        self.maxLines = maxLines
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        text = try container.decode(String.self, forKey: .text)
        let rawStyle = try container.decode(String.self, forKey: .style).trimmingCharacters(in: .whitespaces).lowercased()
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
        maxLines = try container.decode(Int.self, forKey: .maxLines)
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
