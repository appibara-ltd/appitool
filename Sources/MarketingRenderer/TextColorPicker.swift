#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// Picks the text color (dark gray or white) that reads best over the pixels actually
/// behind the text: background color, background image and screenshot together.
enum TextColorPicker {
    static let candidates: [RGBColor] = [.darkText, .white]
    /// Contrast is judged at this percentile of the pixels behind the text, so a few
    /// outlier pixels don't decide, but a partly unreadable area still counts.
    static let percentile = 0.05
    /// WCAG minimum contrast for large text; below this a warning is reported.
    static let minimumReadableContrast = 3.0
    /// Upper bound on pixels read per area; larger areas are sampled on a grid.
    static let maxSamples = 20_000

    struct Choice: Equatable {
        var color: RGBColor
        /// Contrast at `percentile` for the chosen color.
        var contrast: Double
    }

    /// `rect` is in top-left canvas coordinates. The canvas must be opaque (the renderer
    /// fills it with the background color first). Returns nil if the rect is outside the canvas.
    static func pick(in canvas: Canvas, rect: CGRect) -> Choice? {
        let bounds = rect.intersection(canvas.bounds).integral
        guard !bounds.isNull, bounds.width >= 1, bounds.height >= 1 else { return nil }

        let pixels = canvas.pixels
        let bytesPerRow = canvas.width * 4
        let step = max(1, Int((Double(bounds.width * bounds.height) / Double(maxSamples)).squareRoot().rounded(.up)))

        // Rows are stored from the top, matching top-left coordinates.
        var luminances: [Double] = []
        luminances.reserveCapacity(maxSamples + 1024)
        for y in stride(from: Int(bounds.minY), to: Int(bounds.maxY), by: step) {
            let row = y * bytesPerRow
            for x in stride(from: Int(bounds.minX), to: Int(bounds.maxX), by: step) {
                let offset = row + x * 4
                luminances.append(
                    0.2126 * linear[Int(pixels[offset])]
                        + 0.7152 * linear[Int(pixels[offset + 1])]
                        + 0.0722 * linear[Int(pixels[offset + 2])]
                )
            }
        }
        guard !luminances.isEmpty else { return nil }

        var best: Choice?
        for candidate in candidates {
            let textLuminance = candidate.relativeLuminance
            var contrasts = luminances.map { (max($0, textLuminance) + 0.05) / (min($0, textLuminance) + 0.05) }
            contrasts.sort()
            let score = contrasts[min(contrasts.count - 1, Int(Double(contrasts.count) * percentile))]
            // Ties keep the earlier candidate (dark gray), matching the solid-color behavior.
            if best == nil || score > best!.contrast + 1e-9 {
                best = Choice(color: candidate, contrast: score)
            }
        }
        return best
    }

    /// sRGB 0...255 → linear light, as in the WCAG relative luminance formula.
    private static let linear: [Double] = (0...255).map { value in
        let c = Double(value) / 255
        return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
}
