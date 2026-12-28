import ArgumentParser
import Foundation
import Rainbow

struct GoogleProductPagesExportCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "export",
        abstract: "Exports a local product page for Play Console: images in order and one listing.csv with all texts."
    )

    @OptionGroup
    var app: GoogleProductPageAppOptions

    @Option(name: .long, help: "Product page to export (ID or exact name).")
    var productPage: String

    @Option(name: .long, help: "Export only this language. Such an export doesn't count for the status 'exported'.")
    var locale: String?

    @Option(name: .shortAndLong, help: "Output folder (defaults to ./google-product-page-<id>).")
    var output: String?

    @Flag(name: .long, help: "Show what would be exported without writing files.")
    var dryRun: Bool = false

    func validate() throws {
        if CLIValues.trimmedNonEmpty(productPage) == nil { throw ValidationError("--product-page can't be empty.") }
    }

    func execute() async throws {
        let store = try app.resolve()
        let page = try store.requirePage(idOrName: productPage.trimmingCharacters(in: .whitespacesAndNewlines))
        guard page.problems.isEmpty else {
            throw CommandError(
                "Product page \(GoogleProductPageSupport.label(page)) has problems; nothing was exported:\n"
                    + page.problems.map { "  • \($0)" }.joined(separator: "\n")
            )
        }
        let wanted = CLIValues.trimmedNonEmpty(locale)
        let locales = page.locales.filter { wanted == nil || $0.caseInsensitiveCompare(wanted!) == .orderedSame }
        guard !locales.isEmpty else {
            throw CommandError("Product page \(GoogleProductPageSupport.label(page)) has no language '\(wanted ?? "")' (available: \(page.locales.joined(separator: ", "))).")
        }

        let files = try GoogleProductPage.fingerprints(folder: page.folder, texts: page.texts, slots: page.slots)
        let slots = page.slots.filter { locales.contains($0.locale) }
            .map { ProductPageExport.Slot(locale: $0.locale, type: $0.type.cliKey, files: $0.files) }
        let export = ProductPageExport(
            pageFolder: page.folder,
            slots: slots,
            texts: ProductPageTexts(
                fields: GoogleProductPage.textFields.map(\.field),
                rows: locales.map { .init(locale: $0, values: page.texts[$0] ?? [:]) }
            )
        )
        let folder = ProductPageExport.folder(output: output, defaultName: "google-product-page-\(page.id)")
        let summary = "\(locales.count) language(s) and \(export.imageCount) image(s) of product page \(GoogleProductPageSupport.label(page))"
        GoogleProductPageSupport.logProblems(page)
        if let changes = Self.changes(of: page, files: files) {
            Log("🔄 Since the last export: \(changes.isEmpty ? "nothing changed" : "\(changes.count) change(s)")")
            for change in changes { Log("   • \(change)".dim) }
        }
        if dryRun {
            try export.check(folder)
            Log("🟡 [Dry Run] Would export \(summary) to \(folder.path)".yellow)
            return
        }
        try export.write(to: folder)
        if locales.count == page.locales.count {
            var file = page.file
            file.lastExport = .init(date: Date(), name: page.name, defaultLanguage: page.file.defaultLanguage, files: files)
            try file.write(to: page.folder)
        }
        Log("🟢 Exported \(summary) to \(folder.path)".green.bold)
        Log("💡 In Play Console, upload \(ProductPageTexts.fileName) to the custom listing with the URL parameter '\(page.id)', compare its texts, and add the images.")
    }

    /// What changed since the last export, or `nil` when there was none.
    static func changes(of page: GoogleProductPage, files: [String: String]) -> [String]? {
        guard let last = page.file.lastExport else { return nil }
        var lines: [String] = []
        if last.name != page.name { lines.append("Name: '\(last.name)' → '\(page.name)'") }
        if last.defaultLanguage != page.file.defaultLanguage {
            lines.append("Default language: \(last.defaultLanguage) → \(page.file.defaultLanguage)")
        }
        for path in Set(last.files.keys).union(files.keys).sorted() where last.files[path] != files[path] {
            let what = last.files[path] == nil ? "Added" : (files[path] == nil ? "Removed" : "Changed")
            lines.append("\(what): \(path)")
        }
        return lines
    }
}
