#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// A phone frame image and its screen area, found from the alpha channel.
struct BezelGeometry {
    /// Pixels with alpha below this count as screen (see-through), above as frame.
    static let screenAlphaThreshold: UInt8 = 128

    let image: RasterImage
    /// Bounding box of the screen area in the frame image's pixels (top-left coordinates).
    let screen: CGRect
    /// Mask the size of the frame image: 255 where the screen is, 0 under the frame.
    /// Edge pixels of the screen get partial values for a smooth, gap-free edge.
    let screenMask: AlphaMask
    /// Set for a frame seen at an angle: the screenshot is drawn onto these corners.
    let perspective: BezelScreen?

    /// Finds the screen: the see-through region connected to the image center. It must be
    /// enclosed by the frame (not touch the image border). `data` is the image's file, which
    /// has the corners of the screen when the frame is seen at an angle.
    static func analyze(_ image: RasterImage, data: Data? = nil, source: String) throws -> BezelGeometry {
        let width = image.width, height = image.height
        guard width > 2, height > 2 else {
            throw MarketingRenderError.bezelScreenNotFound(source)
        }
        let alpha = image.alpha

        let start = (height / 2) * width + width / 2
        guard alpha[start] < screenAlphaThreshold else {
            throw MarketingRenderError.bezelScreenNotFound(source)
        }

        // Flood fill (4-connected) over see-through pixels, collecting the frame pixels
        // that border the screen along the way.
        var inScreen = [Bool](repeating: false, count: width * height)
        var border: [Int] = []
        var stack = [start]
        inScreen[start] = true
        var minX = width, maxX = 0, minY = height, maxY = 0
        while let index = stack.popLast() {
            let x = index % width, y = index / width
            if x == 0 || y == 0 || x == width - 1 || y == height - 1 {
                // The see-through area reaches the image edge: not a screen enclosed by a frame.
                throw MarketingRenderError.bezelScreenNotFound(source)
            }
            minX = min(minX, x); maxX = max(maxX, x)
            minY = min(minY, y); maxY = max(maxY, y)
            for neighbor in [index - 1, index + 1, index - width, index + width] where !inScreen[neighbor] {
                if alpha[neighbor] < screenAlphaThreshold {
                    inScreen[neighbor] = true
                    stack.append(neighbor)
                } else {
                    border.append(neighbor)
                }
            }
        }

        // Mask: full inside the screen; on the two pixel rings of the frame edge, as much
        // as the frame lets through, so anti-aliased edges don't show the background.
        var mask = [UInt8](repeating: 0, count: width * height)
        for index in 0..<mask.count where inScreen[index] { mask[index] = 255 }
        var ring = Set(border)
        for _ in 0..<2 {
            var next = Set<Int>()
            for index in ring where !inScreen[index] {
                mask[index] = max(mask[index], 255 - alpha[index])
                let x = index % width, y = index / width
                if x > 0 { next.insert(index - 1) }
                if x < width - 1 { next.insert(index + 1) }
                if y > 0 { next.insert(index - width) }
                if y < height - 1 { next.insert(index + width) }
            }
            ring = next.subtracting(ring)
        }

        return BezelGeometry(
            image: image,
            screen: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1),
            screenMask: AlphaMask(width: width, height: height, values: mask),
            perspective: try data.flatMap { try BezelScreen.embedded(in: $0, source: source) }
        )
    }
}
