import AppleServices
import ArgumentParser
import Foundation
import Rainbow

struct AppleProductPagesExportCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "export",
        abstract: "Exports the local files of a custom product page for sharing or editing: images in order and one listing.csv with all texts."
    )

    @OptionGroup
    var app: AppleProductPageAppOptions

    @Option(name: .long, help: "Product page to export (ID or exact name).")
    var productPage: String

    @Option(name: .long, help: "Export only this language.")
    var locale: String?

    @Option(name: .shortAndLong, help: "Output folder (defaults to ./apple-product-page-<id>).")
    var output: String?

    @Flag(name: .long, help: "Show what would be exported without writing files.")
    var dryRun: Bool = false

    func validate() throws {
        if CLIValues.trimmedNonEmpty(productPage) == nil { throw ValidationError("--product-page can't be empty.") }
    }

    func execute() async throws {
        let (page, pageFolder) = try await app.resolvePage(productPage)
        let content = try Self.content(of: pageFolder, page: page, locale: CLIValues.trimmedNonEmpty(locale))
        let export = ProductPageExport(pageFolder: pageFolder, slots: content.slots, texts: content.texts)
        let folder = ProductPageExport.folder(output: output, defaultName: "apple-product-page-\(page.id)")
        let summary = "\(content.texts.rows.count) language(s) and \(export.imageCount) image(s) of product page \(AppleProductPageSupport.label(page))"
        if dryRun {
            try export.check(folder)
            Log("🟡 [Dry Run] Would export \(summary) to \(folder.path)".yellow)
            return
        }
        try export.write(to: folder)
        Log("🟢 Exported \(summary) to \(folder.path)".green.bold)
    }

    /// The local files of a page. What `assets upload` and `metadata upload` refuse before a change is refused here too.
    static func content(of pageFolder: URL, page: ProductPageInfo, locale: String?) throws -> (slots: [ProductPageExport.Slot], texts: ProductPageTexts) {
        let available = try ProductPageTexts.languageFolders(of: pageFolder)
        guard !available.isEmpty else {
            throw CommandError(
                "Product page \(AppleProductPageSupport.label(page)) has no local files in \(pageFolder.path).",
                hint: "Get its images with 'appitool apple assets download --product-page \(page.id)'."
            )
        }
        let locales = available.filter { locale == nil || $0.caseInsensitiveCompare(locale!) == .orderedSame }
        guard !locales.isEmpty else {
            throw CommandError("\(pageFolder.path) has no language '\(locale ?? "")' (available: \(available.joined(separator: ", "))).")
        }

        let field = AppleMetadataField.promotionalText.field
        var problems: [String] = []
        var rows: [ProductPageTexts.Row] = []
        var slots: [ProductPageExport.Slot] = []
        for locale in locales {
            var values = try StoreMetadataFiles.read(
                directory: StoreMetadataFiles.directory(storeRoot: pageFolder, locale: locale), fields: AppleMetadataField.allCases.map(\.field)
            )
            let text = values.removeValue(forKey: field.key)
            problems += values.keys.sorted().map { "\(locale)/metadata/\($0).txt can't be set on a product page." }
            problems += StoreMetadataFiles.lengthErrors(locale: locale, fields: [field], local: text.map { [field.key: $0] } ?? [:])
            rows.append(.init(locale: locale, values: text.map { [field.key: $0] } ?? [:]))

            let batches = try ScreenshotFileResolver.imageFolders(in: pageFolder.appendingPathComponent(locale))
            for (name, files) in batches {
                guard let slot = try? AppleAssetSlot.parse(name), slot.isAllowedOnProductPages else {
                    problems.append("\(locale)/\(name)/ is not an image type of custom product pages.")
                    continue
                }
                let limit = slot.creativeType == nil ? AppleScreenshotSyncTask.maxScreenshotsPerSet : 1
                if files.count > limit { problems.append("\(locale)/\(name)/ has \(files.count) images; the limit is \(limit).") }
                for file in files where (try? Data(contentsOf: file, options: .mappedIfSafe)).flatMap(StoreImageHeader.init) == nil {
                    problems.append("\(locale)/\(name)/\(file.lastPathComponent) is not a readable PNG or JPEG.")
                }
                if slots.contains(where: { $0.locale == locale && $0.type == slot.key }) {
                    problems.append("\(locale)/ has more than one folder with \(slot.key) images.")
                }
                slots.append(.init(locale: locale, type: slot.key, files: files))
            }
        }
        guard problems.isEmpty else {
            throw CommandError(
                "Product page \(AppleProductPageSupport.label(page)) has problems; nothing was exported:\n"
                    + problems.map { "  • \($0)" }.joined(separator: "\n")
            )
        }
        return (slots, ProductPageTexts(fields: [field], rows: rows))
    }
}
