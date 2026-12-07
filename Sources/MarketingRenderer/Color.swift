#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// An opaque sRGB color.
public struct RGBColor: Equatable, Sendable, CustomStringConvertible {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public static let white = RGBColor(red: 1, green: 1, blue: 1)
    /// Dark gray used for text on light backgrounds (close to the reference designs).
    public static let darkText = RGBColor(red: 0x33 / 255, green: 0x33 / 255, blue: 0x33 / 255)

    /// Parses `#RRGGBB`, `RRGGBB`, `#RGB` or `RGB` (case-insensitive, surrounding spaces ignored).
    public init(hex: String) throws {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { value.removeFirst() }
        if value.count == 3 {
            value = value.map { "\($0)\($0)" }.joined()
        }
        guard value.count == 6, value.allSatisfy(\.isHexDigit), let number = UInt32(value, radix: 16) else {
            throw MarketingRenderError.invalidColor(hex)
        }
        red = Double((number >> 16) & 0xFF) / 255
        green = Double((number >> 8) & 0xFF) / 255
        blue = Double(number & 0xFF) / 255
    }

    /// Parses a `bg_color`: `#RRGGBB`/`#RGB` (opaque), `#RRGGBBAA` (alpha 00...FF),
    /// `transparent` (`#00000000`) or blank (white).
    static func background(_ value: String) throws -> (color: RGBColor, alpha: Double) {
        var hex = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if hex.isEmpty { return (.white, 1) }
        if hex.lowercased() == "transparent" { return (RGBColor(red: 0, green: 0, blue: 0), 0) }
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 8 else {
            do {
                return (try RGBColor(hex: hex), 1)
            } catch {
                throw MarketingRenderError.invalidContent("bg_color \"\(value)\" is not a color. Use #RRGGBB, #RGB, #RRGGBBAA or \"transparent\".")
            }
        }
        guard hex.allSatisfy(\.isHexDigit), let number = UInt32(hex, radix: 16) else {
            throw MarketingRenderError.invalidContent("bg_color \"\(value)\" is not a color. Use #RRGGBB, #RGB, #RRGGBBAA or \"transparent\".")
        }
        let color = RGBColor(
            red: Double((number >> 24) & 0xFF) / 255, green: Double((number >> 16) & 0xFF) / 255, blue: Double((number >> 8) & 0xFF) / 255
        )
        return (color, Double(number & 0xFF) / 255)
    }

    public var description: String {
        "#" + [red, green, blue].map { component in
            let hex = String(Int((component * 255).rounded()), radix: 16, uppercase: true)
            return hex.count < 2 ? "0" + hex : hex
        }.joined()
    }

    /// WCAG relative luminance (0 = black, 1 = white).
    public var relativeLuminance: Double {
        func linear(_ c: Double) -> Double {
            c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG contrast ratio between two colors (1...21).
    public func contrastRatio(with other: RGBColor) -> Double {
        let a = relativeLuminance, b = other.relativeLuminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// The text color (dark gray or white) that reads best on this background.
    public var readableTextColor: RGBColor {
        contrastRatio(with: .darkText) >= contrastRatio(with: .white) ? .darkText : .white
    }
}
