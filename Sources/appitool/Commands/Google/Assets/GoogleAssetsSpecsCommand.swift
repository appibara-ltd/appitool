import ArgumentParser
import Foundation
import GoogleServices
import Rainbow

struct GoogleAssetsSpecsCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "specs",
        abstract: "Shows Google Play Console image specs for store screenshots and graphic assets."
    )

    @Option(name: .shortAndLong, help: "Show only one kind (screenshot, graphic) or one image type (e.g. phone, tablet7, icon, feature-graphic). Omit to show all.")
    var type: String?

    func execute() async throws {
        let (kinds, imageTypeFilter) = try Self.resolveFilter(type)

        for kind in kinds {
            let heading = kind == .graphic ? "Store graphics" : "Screenshots by device type"
            Log("\n📐 \(heading)".bold)

            let matches = GooglePlayImageType.allCases.filter { imageType in
                imageType.spec.kind == kind && (imageTypeFilter == nil || imageType == imageTypeFilter)
            }
            for imageType in matches {
                logSpec(for: imageType)
            }
        }
        Log("")
    }

    static func resolveFilter(_ rawType: String?) throws -> (kinds: [GooglePlayImageSpec.Kind], imageType: GooglePlayImageType?) {
        guard let raw = CLIValues.trimmedNonEmpty(rawType) else {
            return (GooglePlayImageSpec.Kind.allCases, nil)
        }
        switch raw.lowercased() {
        case "screenshot", "screenshots":
            return ([.screenshot], nil)
        case "graphic", "graphics":
            return ([.graphic], nil)
        default:
            if let imageType = try? GooglePlayImageType.parse(raw) {
                return ([imageType.spec.kind], imageType)
            }
            throw ValidationError("Unsupported specs type '\(raw)'. Valid values: screenshot, graphic, or an image type (see `google assets types`).")
        }
    }

    private func logSpec(for imageType: GooglePlayImageType) {
        let spec = imageType.spec
        Log("\n  • -t \(imageType.cliKey) ".cyan.bold + "\(spec.displayName) [API: \(imageType.rawValue)]".dim)
        Log("    Required: ".dim + spec.requirement.description)
        Log("    Size:     ".dim + sizeText(spec) + " (\(spec.aspectRatio))")
        Log("    Formats:  ".dim + spec.fileExtensions.joined(separator: ", "))
        if let maxFileSize = spec.maxFileSize {
            Log("    Max size: ".dim + ByteCountFormatter.string(fromByteCount: Int64(maxFileSize), countStyle: .binary))
        }
        Log("    Alpha:    ".dim + (spec.alphaAllowed ? "allowed" : "not allowed"))
        let countText = spec.minCount == spec.maxCount
            ? "\(spec.maxCount) per locale"
            : "\(spec.minCount)–\(spec.maxCount) per locale"
        Log("    Count:    ".dim + countText)
        if let note = spec.note {
            Log("    Note:     ".dim + note)
        }
    }

    private func sizeText(_ spec: GooglePlayImageSpec) -> String {
        if spec.minWidth == spec.maxWidth && spec.minHeight == spec.maxHeight {
            return "\(spec.minWidth) x \(spec.minHeight)"
        }
        return "\(spec.minWidth) x \(spec.minHeight) to \(spec.maxWidth) x \(spec.maxHeight)"
    }
}
