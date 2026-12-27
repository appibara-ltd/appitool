#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// The screen of a frame seen at an angle: its flat size and where its corners are in the
/// frame image. Read from a text chunk of the frame's PNG, so a frame and its corners are
/// always together:
///
///     appitool-screen\0{"version":1,"size":[1206,2622],"corners":[[594.74,54.11],…]}
struct BezelScreen: Equatable {
    /// Keyword of the PNG `tEXt` chunk.
    static let keyword = "appitool-screen"

    /// The flat screen; only its aspect ratio matters.
    let size: CGSize
    /// Top left, top right, bottom right and bottom left corner in the image's pixels
    /// (top-left coordinates), before rounding: they may lie under the frame or outside the image.
    let corners: [CGPoint]

    private struct Stored: Decodable {
        var version: Int
        var size: [Double]
        var corners: [[Double]]
    }

    /// The screen stored in a frame file; nil when it has none (a frame seen from the front).
    /// `source` names the file in errors.
    static func embedded(in data: Data, source: String) throws -> BezelScreen? {
        let prefix = Array(keyword.utf8) + [0]
        let text: Data? = data.withUnsafeBytes { bytes in
            var found: Data?
            PNGChunks.forEach(in: bytes) { type, range in
                guard type == "tEXt", bytes[range].starts(with: prefix) else { return true }
                found = Data(bytes[range].dropFirst(prefix.count))
                return false
            }
            return found
        }
        return try text.map { try BezelScreen(json: $0, source: source) }
    }

    init(json: Data, source: String) throws {
        func invalid(_ reason: String) -> MarketingRenderError { .bezelScreenInvalid(source: source, reason: reason) }
        guard let stored = try? JSONDecoder().decode(Stored.self, from: json) else {
            throw invalid("it needs \"version\", \"size\" [width, height] and \"corners\" [[x, y], …]")
        }
        guard stored.version == 1 else { throw invalid("version \(stored.version) is not supported") }
        guard stored.size.count == 2, stored.size.allSatisfy({ $0.isFinite && $0 > 0 }) else {
            throw invalid("\"size\" must be two numbers > 0")
        }
        guard stored.corners.count == 4, stored.corners.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isFinite) }) else {
            throw invalid("\"corners\" must be four [x, y] points")
        }
        let points = stored.corners.map { CGPoint(x: $0[0], y: $0[1]) }
        // y points down, so going clockwise every turn has a positive cross product.
        let isClockwise = points.indices.allSatisfy { index in
            let a = points[index], b = points[(index + 1) % 4], c = points[(index + 2) % 4]
            return (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x) > 1e-6
        }
        guard isClockwise else {
            throw invalid("\"corners\" must go clockwise from the top left corner and form a convex shape")
        }
        size = CGSize(width: stored.size[0], height: stored.size[1])
        corners = points
    }
}
