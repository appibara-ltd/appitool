import Foundation

/// Image signatures and PNG dimensions from the file header.
public enum ImageHeader {
    public enum Format: String, Sendable {
        case png
        case jpeg
        case unknown
    }

    /// Accepted App Store screenshot sizes (portrait; landscape is the same pair swapped).
    public static let acceptedSizes: [(Int, Int)] = [
        (1260, 2736), (1290, 2796), (1320, 2868), (1284, 2778), (1242, 2688), (1179, 2556),
        (1206, 2622), (1170, 2532), (1125, 2436), (1080, 2340), (1242, 2208), (750, 1334),
        (640, 1096), (640, 1136), (640, 920), (640, 960), (2064, 2752), (2048, 2732),
        (1488, 2266), (1668, 2420), (1668, 2388), (1640, 2360), (1668, 2224), (1536, 2008),
        (1536, 2048), (768, 1004), (768, 1024),
    ]

    static func header(_ url: URL, count: Int) -> [UInt8]? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: count) else { return [] }
        return [UInt8](data)
    }

    /// PNG or JPEG by the file signature, else unknown.
    public static func format(of url: URL) -> Format {
        guard let bytes = header(url, count: 8) else { return .unknown }
        if bytes.count >= 8, bytes == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] { return .png }
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF { return .jpeg }
        return .unknown
    }

    /// Width and height from the IHDR chunk, or nil.
    public static func pngDimensions(of url: URL) -> (width: Int, height: Int)? {
        guard format(of: url) == .png, let bytes = header(url, count: 24), bytes.count >= 24 else { return nil }
        let width = bytes[16..<20].reduce(0) { $0 * 256 + Int($1) }
        let height = bytes[20..<24].reduce(0) { $0 * 256 + Int($1) }
        return (width, height)
    }

    /// True when the size, in either orientation, is one App Store Connect accepts for screenshots.
    public static func isAcceptedScreenshotSize(width: Int, height: Int) -> Bool {
        acceptedSizes.contains { ($0.0 == width && $0.1 == height) || ($0.1 == width && $0.0 == height) }
    }
}
