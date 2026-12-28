import ArgumentParser
import Foundation
import GoogleServices
import Rainbow

/// Creates the local folder of a page. It makes something or fails; it never does nothing.
struct GoogleProductPagesCreateCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "create",
        abstract: "Creates the local folder of a product page, empty or as a copy of the default listing."
    )

    @OptionGroup
    var app: GooglePlayAppOptions

    @Option(name: .shortAndLong, help: "Name of the product page (defaults to '\(AppleProductPageSelection.defaultName)').")
    var name: String?

    @Option(name: .long, help: "ID of the page: the 'listing=' part of its store link, which can't change later (defaults to one made from the name).")
    var id: String?

    @Option(name: .long, help: "Default language of the page, e.g. en-US (defaults to the one of the default listing).")
    var locale: String?

    @Flag(name: .long, help: "Copy the texts and images of the default listing from Google Play.")
    var copyDefault: Bool = false

    @Flag(name: .long, help: "Show what would be created without creating it.")
    var dryRun: Bool = false

    @Flag(name: .long, help: "Output raw JSON.")
    var json: Bool = false

    var logsToStandardError: Bool { json }

    func validate() throws {
        if name != nil && CLIValues.trimmedNonEmpty(name) == nil { throw ValidationError("--name can't be empty.") }
        if let id, let problem = GoogleProductPageID.problem(id) { throw ValidationError(problem) }
        if let locale, !GoogleMetadataUploadCommand.isLanguageTag(locale) {
            throw ValidationError("'\(locale)' is not a language code (e.g. en-US, tr-TR).")
        }
        if dryRun && json {
            throw ValidationError("--json can't be combined with --dry-run: nothing is created.")
        }
    }

    func execute() async throws {
        let store = GoogleProductPageStore(packageName: try app.requirePackageName())
        let pageName = CLIValues.trimmedNonEmpty(name) ?? AppleProductPageSelection.defaultName
        let pageId = id ?? GoogleProductPageID.make(from: pageName)
        if let problem = GoogleProductPageID.problem(pageId) {
            throw CommandError("Can't make an ID from the name '\(pageName)': \(problem)", hint: "Choose one with --id.")
        }
        if let existing = try store.page(id: pageId) {
            throw CommandError(
                "Local product page \(GoogleProductPageSupport.label(existing)) already exists; nothing was created.",
                hint: "Choose another ID with --id, or change its name with 'appitool google product-pages update'."
            )
        }
        // Two pages with one name can't be told apart by --name.
        if let namesake = try store.page(named: pageName) {
            throw CommandError("Local product page \(GoogleProductPageSupport.label(namesake)) already has this name; nothing was created.")
        }
        let folder = store.folder(pageId)
        // `marketing batch` may have rendered images into the folder already; those are kept.
        let folderExists = FileManager.default.fileExists(atPath: folder.path)
        if copyDefault && folderExists {
            throw CommandError(
                "\(folder.path) already has files, so the default listing was not copied into it.",
                hint: "Leave out --copy-default to make the folder a page as it is, or move it away first."
            )
        }

        if copyDefault {
            try await createCopy(store: store, id: pageId, name: pageName)
        } else {
            let language = try locale ?? Self.localDefaultLanguage(store: store)
            if dryRun {
                Log("🟡 [Dry Run] Would create local product page '\(pageName)' [ID: \(pageId)] (\(language)) in \(folder.path)".yellow)
                return
            }
            try FileManager.default.createDirectory(
                at: StoreMetadataFiles.directory(storeRoot: folder, locale: language), withIntermediateDirectories: true
            )
            try GoogleProductPageFile(name: pageName, defaultLanguage: language).write(to: folder)
        }
        if dryRun { return }

        let page = try store.requirePage(id: pageId)
        if json {
            print(try AppleProductPageJSON.string(GoogleProductPageJSON(page: page, packageName: store.packageName)))
            return
        }
        Log("🟢 Created local product page \(GoogleProductPageSupport.label(page)).".green.bold)
        GoogleProductPageSupport.logDetails(page, packageName: store.packageName)
        if !page.problems.isEmpty {
            Log("💡 Add the texts and images, then run 'appitool google product-pages check --product-page \(page.id)'.")
        }
    }

    /// The default language of the locally stored default listing, or its only language.
    static func localDefaultLanguage(store: GoogleProductPageStore) throws -> String {
        let field = GoogleStoreField.defaultLanguage.field
        let values = try StoreMetadataFiles.read(
            directory: StoreMetadataFiles.storeDirectory(storeRoot: store.defaultStoreRoot), fields: [field]
        )
        if let language = values[field.key], GoogleMetadataUploadCommand.isLanguageTag(language) { return language }
        let locales = StoreMetadataFiles.locales(storeRoot: store.defaultStoreRoot)
        if locales.count == 1 { return locales[0] }
        throw CommandError(
            "The default language of the page is unknown.",
            hint: "Give it with --locale (e.g. --locale en-US), or use --copy-default to copy the default listing."
        )
    }

    /// Copies the default listing into a hidden folder first, so a failed download leaves no half page behind.
    private func createCopy(store: GoogleProductPageStore, id: String, name: String) async throws {
        let service = try app.requireService()
        Log("🔍 Fetching the default listing of '\(store.packageName)'...".dim)
        let fetched = try await service.withEditSession(packageName: store.packageName, commit: false) { editId in
            let listings = try await service.listListings(packageName: store.packageName, editId: editId)
            let details = try await service.fetchAppDetails(packageName: store.packageName, editId: editId)
            var images: [(language: String, type: GooglePlayImageType, images: [GooglePlayImage])] = []
            for listing in listings {
                for type in GooglePlayImageType.allCases {
                    let found = try await service.listImages(
                        packageName: store.packageName, editId: editId, language: listing.language, imageType: type
                    )
                    if !found.isEmpty { images.append((listing.language, type, found)) }
                }
            }
            return (listings: listings, details: details, images: images)
        }
        guard let language = locale ?? CLIValues.trimmedNonEmpty(fetched.details.defaultLanguage) ?? fetched.listings.first?.language,
              fetched.listings.contains(where: { $0.language.caseInsensitiveCompare(language) == .orderedSame }) else {
            throw CommandError("The default listing has no texts\(locale.map { " in '\($0)'" } ?? ""); nothing was created.")
        }
        let imageCount = fetched.images.reduce(0) { $0 + $1.images.count }
        let summary = "\(fetched.listings.count) language(s) and \(imageCount) image(s)"
        if dryRun {
            Log("🟡 [Dry Run] Would create local product page '\(name)' [ID: \(id)] (\(language)) with \(summary) of the default listing in \(store.folder(id).path)".yellow)
            return
        }

        Log("📥 Copying \(summary)...".dim)
        let fm = FileManager.default
        let partial = store.root.appendingPathComponent(".\(id)-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: partial) }
        for listing in fetched.listings {
            let values = listing.metadataValues
            try StoreMetadataFiles.write(
                directory: StoreMetadataFiles.directory(storeRoot: partial, locale: listing.language),
                values: GoogleProductPage.textFields.map { (field: $0.field, value: values[$0.rawValue] ?? nil) }
            )
        }
        for slot in fetched.images {
            let folder = partial.appendingPathComponent(slot.language).appendingPathComponent(slot.type.cliKey)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for (offset, image) in slot.images.enumerated() {
                guard let url = image.url.flatMap(GooglePlayService.fullResolutionImageURL) else {
                    throw CommandError("Google Play gave no download link for image \(offset + 1) of \(slot.language)/\(slot.type.cliKey); nothing was created.")
                }
                let (data, contentType) = try await service.downloadImageData(from: url)
                let filename = ScreenshotFileResolver.orderPrefixedFilename(
                    index: offset + 1, totalCount: slot.images.count, originalName: nil,
                    fileExtension: ScreenshotFileResolver.detectImageExtension(contentType: contentType, data: data)
                )
                try data.write(to: folder.appendingPathComponent(filename))
            }
        }
        try GoogleProductPageFile(name: name, defaultLanguage: language).write(to: partial)
        try fm.moveItem(at: partial, to: store.folder(id))

        if fetched.listings.contains(where: { CLIValues.trimmedNonEmpty($0.video) != nil }) {
            Log("💡 The default listing has a video. It is not part of the local page; add it in Play Console.")
        }
    }
}
