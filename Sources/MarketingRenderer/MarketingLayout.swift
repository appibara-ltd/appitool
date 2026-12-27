#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// Where everything goes on a marketing image, always loaded from JSON (file path or URL).
/// No layout is built in; `docs/public/marketing/layouts/` in the repository holds examples.
///
/// All positions and sizes are pixels on the reference `canvas`. When rendering at
/// another size, x/width scale with the output width, y/height with the output height,
/// and font sizes, gaps and the image width with the smaller of the two factors.
///
/// Every key is required except `header.alignment`, `footer.alignment`, `font.name` and
/// `images[].shadow`, which were added later and have defaults.
/// Every slot has a fixed position. Empty fields leave their slot blank; nothing moves.
/// Draw order: background, image, then header, tags and footer on top of it.
/// JSON keys are snake_case (`max_size`, `line_height`, `min_gap`, ...).
public struct MarketingLayout: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var canvas: Size
    public var header: TextSlot
    public var tags: TagSlot
    /// Image slots. The content's `images[i]` goes into `images[i]`.
    public var images: [ImageSlot]
    public var footer: TextSlot

    public init(version: Int = MarketingLayout.currentVersion, canvas: Size, header: TextSlot, tags: TagSlot, images: [ImageSlot], footer: TextSlot) {
        self.version = version
        self.canvas = canvas
        self.header = header
        self.tags = tags
        self.images = images
        self.footer = footer
    }

    public struct Size: Codable, Equatable, Sendable {
        public var width: Double
        public var height: Double
        public init(width: Double, height: Double) { self.width = width; self.height = height }
    }

    public struct Frame: Codable, Equatable, Sendable {
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double
        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x; self.y = y; self.width = width; self.height = height
        }
    }

    /// Header or footer. Text shrinks from `maxSize` to `minSize` to fit `maxLines`
    /// and the frame height; if it still doesn't fit it is truncated with "…".
    public struct TextSlot: Codable, Equatable, Sendable {
        public var frame: Frame
        public var font: Font
        /// Distance between baselines as a multiple of the font size.
        public var lineHeight: Double
        public var maxLines: Int
        /// Where lines sit in the frame. Optional in JSON, `leading` by default.
        public var alignment: TextAlignment

        enum CodingKeys: String, CodingKey {
            case frame, font, alignment
            case lineHeight = "line_height"
            case maxLines = "max_lines"
        }

        public struct Font: Codable, Equatable, Sendable {
            public var maxSize: Double
            public var minSize: Double
            public var weight: FontWeight
            /// Named font (`RenderOptions.fonts`) for the whole text. Optional; nil (or empty) is the main font.
            public var name: String?

            enum CodingKeys: String, CodingKey {
                case weight, name
                case maxSize = "max_size"
                case minSize = "min_size"
            }
            public init(maxSize: Double, minSize: Double, weight: FontWeight, name: String? = nil) {
                self.maxSize = maxSize; self.minSize = minSize; self.weight = weight; self.name = name
            }
        }

        public init(frame: Frame, font: Font, lineHeight: Double, maxLines: Int, alignment: TextAlignment = .leading) {
            self.frame = frame; self.font = font; self.lineHeight = lineHeight; self.maxLines = maxLines; self.alignment = alignment
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            frame = try container.decode(Frame.self, forKey: .frame)
            font = try container.decode(Font.self, forKey: .font)
            lineHeight = try container.decode(Double.self, forKey: .lineHeight)
            maxLines = try container.decode(Int.self, forKey: .maxLines)
            alignment = try container.decodeIfPresent(TextAlignment.self, forKey: .alignment) ?? .leading
        }
    }

    /// Tags are drawn on one line, vertically centered in the frame. Tags that don't fit are dropped.
    public struct TagSlot: Codable, Equatable, Sendable {
        public var frame: Frame
        public var font: Font
        /// Default style for tags whose `style` is empty.
        public var style: TagStyle
        /// Default maximum lines inside a tag for tags whose `max_lines` is 0.
        public var maxLines: Int
        /// Minimum gap between tags.
        public var minGap: Double
        public var distribution: Distribution

        enum CodingKeys: String, CodingKey {
            case frame, font, style, distribution
            case maxLines = "max_lines"
            case minGap = "min_gap"
        }

        public struct Font: Codable, Equatable, Sendable {
            public var size: Double
            public var weight: FontWeight
            /// Named font (`RenderOptions.fonts`) for every tag. Optional; nil (or empty) is the main font.
            public var name: String?
            public init(size: Double, weight: FontWeight, name: String? = nil) { self.size = size; self.weight = weight; self.name = name }
        }

        public enum Distribution: String, Codable, Sendable, CaseIterable {
            /// First tag at one edge, last at the other, equal gaps in between.
            case spaceBetween = "space_between"
            /// Tags packed from the start edge with `minGap` between them.
            case leading
            /// Tags packed in the middle of the frame with `minGap` between them.
            case center
        }

        public init(frame: Frame, font: Font, style: TagStyle = .plain, maxLines: Int = 1, minGap: Double, distribution: Distribution) {
            self.frame = frame; self.font = font; self.style = style; self.maxLines = maxLines
            self.minGap = minGap; self.distribution = distribution
        }
    }

    /// Where the screenshot (or, with a bezel, the bezel's screen area) goes. Its height
    /// comes from its own aspect ratio. The `anchor` point of the image is placed at (`x`, `y`):
    /// e.g. `top center` puts the middle of its top edge there (the image bleeds off the
    /// bottom if it is tall enough), `bottom left` its bottom-left corner. Same values as
    /// `bg_image.position`. The image may run past any edge of the canvas.
    public struct ImageSlot: Codable, Equatable, Sendable {
        public var width: Double
        public var anchor: BackgroundPosition
        public var x: Double
        public var y: Double
        /// Rotation of the whole device (screenshot and bezel together).
        public var rotation: Rotation
        /// Drop shadow behind the device. Optional in JSON; none by default.
        public var shadow: Shadow

        enum CodingKeys: String, CodingKey { case width, anchor, x, y, rotation, shadow }

        public init(width: Double, anchor: BackgroundPosition, x: Double, y: Double, rotation: Rotation = Rotation(), shadow: Shadow = Shadow()) {
            self.width = width; self.anchor = anchor; self.x = x; self.y = y; self.rotation = rotation; self.shadow = shadow
        }

        /// A soft shadow of the device's shape (screenshot and bezel, rotated), drawn just
        /// before the device, so devices drawn later shadow the ones below them.
        /// `blur` and the offsets are layout pixels and scale like the image width.
        public struct Shadow: Codable, Equatable, Sendable {
            /// Hex color.
            public var color: String
            /// 0 (no shadow) ... 1. Multiplied by the content image's opacity.
            public var opacity: Double
            /// Blur radius as in CSS `box-shadow` (the Gaussian's standard deviation is half of it). 0 is a hard edge.
            public var blur: Double
            /// Shift; positive moves the shadow right.
            public var offsetX: Double
            /// Shift; positive moves the shadow down.
            public var offsetY: Double

            enum CodingKeys: String, CodingKey {
                case color, opacity, blur
                case offsetX = "offset_x"
                case offsetY = "offset_y"
            }

            public init(color: String = "#000000", opacity: Double = 0, blur: Double = 0, offsetX: Double = 0, offsetY: Double = 0) {
                self.color = color; self.opacity = opacity; self.blur = blur; self.offsetX = offsetX; self.offsetY = offsetY
            }

            /// Every key is optional: black, no shadow, no blur, no offset.
            public init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                color = try container.decodeIfPresent(String.self, forKey: .color) ?? "#000000"
                opacity = try container.decodeIfPresent(Double.self, forKey: .opacity) ?? 0
                blur = try container.decodeIfPresent(Double.self, forKey: .blur) ?? 0
                offsetX = try container.decodeIfPresent(Double.self, forKey: .offsetX) ?? 0
                offsetY = try container.decodeIfPresent(Double.self, forKey: .offsetY) ?? 0
            }
        }

        /// Turns the device by `degree` around its `anchor` point. The point is on the
        /// device's bounds: the bezel's outer frame, or the screenshot when there is no bezel.
        public struct Rotation: Codable, Equatable, Sendable {
            public var anchor: BackgroundPosition
            /// Positive turns clockwise, negative counter-clockwise. -360...360.
            public var degree: Int

            enum CodingKeys: String, CodingKey { case anchor, degree }

            public init(anchor: BackgroundPosition = .center, degree: Int = 0) {
                self.anchor = anchor; self.degree = degree
            }

            public init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                anchor = try decodeAnchor(container, .anchor)
                // Read as a number first: JSONDecoder reports 12.5 → Int without the key's path.
                let value = try container.decode(Double.self, forKey: .degree)
                guard value.rounded() == value, abs(value) <= 100_000 else {
                    throw DecodingError.dataCorruptedError(
                        forKey: .degree, in: container, debugDescription: "degree must be a whole number, got \(value)"
                    )
                }
                degree = Int(value)
            }
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            width = try container.decode(Double.self, forKey: .width)
            anchor = try decodeAnchor(container, .anchor)
            x = try container.decode(Double.self, forKey: .x)
            y = try container.decode(Double.self, forKey: .y)
            rotation = try container.decode(Rotation.self, forKey: .rotation)
            shadow = try container.decodeIfPresent(Shadow.self, forKey: .shadow) ?? Shadow()
        }
    }
}

/// Where the lines of a text sit in its frame. `leading` and `trailing` follow the writing
/// direction: with right-to-left text, `leading` is the right edge.
public enum TextAlignment: String, Codable, Sendable, CaseIterable {
    case leading, center, trailing
}

public enum FontWeight: String, Codable, Sendable, CaseIterable {
    case regular, medium, semibold, bold, heavy, black
}

/// Decodes a layout anchor. Unlike `bg_image.position`, an empty value is an error here.
private func decodeAnchor<Key: CodingKey>(_ container: KeyedDecodingContainer<Key>, _ key: Key) throws -> BackgroundPosition {
    let raw = try container.decode(String.self, forKey: key)
    if raw.trimmingCharacters(in: .whitespaces).isEmpty {
        throw DecodingError.dataCorruptedError(
            forKey: key, in: container,
            debugDescription: "\(key.stringValue) must not be empty. Use one of: \(BackgroundPosition.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", "))."
        )
    }
    return try container.decode(BackgroundPosition.self, forKey: key)
}

// MARK: - Loading

extension MarketingLayout {
    /// Decodes and validates a layout from JSON.
    public static func decode(from data: Data) throws -> MarketingLayout {
        let layout: MarketingLayout
        do {
            layout = try JSONDecoder().decode(MarketingLayout.self, from: data)
        } catch let error as DecodingError {
            throw MarketingRenderError.invalidLayout(readableMessage(for: error))
        }
        try layout.validate()
        return layout
    }

    /// Loads a layout from an http(s) URL, `file://` URL or file path (relative paths are
    /// resolved against `baseDirectory`, then the current directory).
    public static func load(from source: String, baseDirectory: URL? = nil) async throws -> MarketingLayout {
        guard let data = try await ResourceLoader.fetch(source, baseDirectory: baseDirectory) else {
            throw MarketingRenderError.layoutNotFound(source)
        }
        return try decode(from: data)
    }

    /// Pretty-printed JSON in the same format `decode(from:)` reads.
    public func encodedJSON() throws -> Data {
        try OrderedJSON.encode(self, keyOrder: [
            "version", "canvas", "header", "tags", "images", "footer",
            "frame", "font", "x", "y", "width", "height", "max_size", "min_size", "size", "weight", "name",
            "style", "line_height", "max_lines", "alignment", "min_gap", "distribution", "anchor",
        ], overrides: [
            "images": ["width", "anchor", "x", "y", "rotation", "shadow"], "rotation": ["anchor", "degree"],
            "shadow": ["color", "opacity", "blur", "offset_x", "offset_y"],
        ])
    }

    /// Checks values that JSON decoding can't (ranges, frames inside the canvas).
    public func validate() throws {
        func fail(_ message: String) -> MarketingRenderError { .invalidLayout(message) }

        guard version == Self.currentVersion else {
            throw fail("unsupported version \(version), expected \(Self.currentVersion)")
        }
        guard canvas.width > 0, canvas.height > 0 else {
            throw fail("canvas width and height must be greater than 0")
        }
        func check(_ frame: Frame, _ name: String) throws {
            guard frame.width > 0, frame.height > 0 else { throw fail("\(name).frame width and height must be greater than 0") }
            guard frame.x >= 0, frame.y >= 0, frame.x + frame.width <= canvas.width, frame.y + frame.height <= canvas.height else {
                throw fail("\(name).frame must be inside the \(Int(canvas.width))x\(Int(canvas.height)) canvas")
            }
        }
        for (slot, name) in [(header, "header"), (footer, "footer")] {
            try check(slot.frame, name)
            guard slot.font.minSize > 0, slot.font.minSize <= slot.font.maxSize else {
                throw fail("\(name).font needs 0 < min_size <= max_size")
            }
            guard slot.lineHeight > 0 else { throw fail("\(name).line_height must be greater than 0") }
            guard slot.maxLines >= 1 else { throw fail("\(name).max_lines must be at least 1") }
        }
        try check(tags.frame, "tags")
        guard tags.font.size > 0 else { throw fail("tags.font.size must be greater than 0") }
        guard tags.minGap >= 0 else { throw fail("tags.min_gap must not be negative") }
        guard tags.maxLines >= 1 else { throw fail("tags.max_lines must be at least 1") }
        for (index, image) in images.enumerated() {
            let name = "images[\(index)]"
            guard image.width > 0 else { throw fail("\(name).width must be greater than 0") }
            guard (0...canvas.width).contains(image.x) else { throw fail("\(name).x must be between 0 and the canvas width") }
            guard (0...canvas.height).contains(image.y) else { throw fail("\(name).y must be between 0 and the canvas height") }
            guard (-360...360).contains(image.rotation.degree) else { throw fail("\(name).rotation.degree must be between -360 and 360") }
            let shadow = image.shadow
            guard (0...1).contains(shadow.opacity) else { throw fail("\(name).shadow.opacity must be between 0 and 1") }
            guard shadow.blur >= 0, shadow.blur <= 1000 else { throw fail("\(name).shadow.blur must be between 0 and 1000") }
            guard shadow.offsetX.isFinite, shadow.offsetY.isFinite, abs(shadow.offsetX) <= 10_000, abs(shadow.offsetY) <= 10_000 else {
                throw fail("\(name).shadow offsets must be between -10000 and 10000")
            }
            guard (try? RGBColor(hex: shadow.color)) != nil else { throw fail("\(name).shadow.color \"\(shadow.color)\" is not #RRGGBB or #RGB") }
        }
    }
}

/// Turns a DecodingError into a short message naming the offending key.
func readableMessage(for error: DecodingError) -> String {
    func path(_ codingPath: [CodingKey]) -> String {
        codingPath.reduce(into: "") { result, key in
            if let index = key.intValue {
                result += "[\(index)]"
            } else {
                result += (result.isEmpty ? "" : ".") + key.stringValue
            }
        }
    }
    switch error {
    case let .keyNotFound(key, context):
        let parent = path(context.codingPath)
        return "missing key \"\(parent.isEmpty ? "" : parent + ".")\(key.stringValue)\""
    case let .typeMismatch(_, context):
        return "wrong type for \"\(path(context.codingPath))\": \(context.debugDescription)"
    case let .valueNotFound(_, context):
        return "null value for \"\(path(context.codingPath))\""
    case let .dataCorrupted(context):
        if context.codingPath.isEmpty {
            return "invalid JSON: \(context.underlyingError.map { $0.localizedDescription } ?? context.debugDescription)"
        }
        return "invalid value for \"\(path(context.codingPath))\": \(context.debugDescription)"
    @unknown default:
        return error.localizedDescription
    }
}

// MARK: - Scaling

/// Converts layout pixels (on the layout's canvas) to output pixels.
struct LayoutMetrics {
    let width: Double
    let height: Double
    let scaleX: Double
    let scaleY: Double

    init(canvas: MarketingLayout.Size, width: Double, height: Double) {
        self.width = width
        self.height = height
        scaleX = width / canvas.width
        scaleY = height / canvas.height
    }

    /// Scale for font sizes, gaps and the image width. Using the smaller factor keeps
    /// text and screenshot proportions when the output aspect ratio differs from the canvas.
    var uniformScale: Double { min(scaleX, scaleY) }

    /// Output width/height ratio divided by the canvas ratio (1 = same aspect ratio).
    var aspectDeviation: Double { scaleX / scaleY }

    /// Frame in output pixels, top-left origin.
    func rect(_ frame: MarketingLayout.Frame) -> CGRect {
        CGRect(x: frame.x * scaleX, y: frame.y * scaleY, width: frame.width * scaleX, height: frame.height * scaleY)
    }
}
