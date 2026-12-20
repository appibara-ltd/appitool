import ArgumentParser
import Foundation
import GoogleServices
import Rainbow

struct GoogleMetadataUploadCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "upload",
        abstract: "Uploads changed Google Play listing text from <locale>/metadata/<field>.txt files in one edit (only fields that differ are sent)."
    )

    @OptionGroup
    var app: GooglePlayAppOptions

    @Option(name: .long, help: "Upload only this BCP-47 language (e.g. en-US). Omit to upload every local language.")
    var locale: String?

    @Flag(name: .long, help: "Validate the edit session without committing changes.")
    var validateOnly: Bool = false

    @Flag(name: .long, help: "Commit changes without automatically sending them for review.")
    var changesNotSentForReview: Bool = false

    @Flag(name: .long, help: "Show the per-field changes without sending them.")
    var dryRun: Bool = false

    @Option(name: [.customShort("f"), .customLong("file")], help: "Metadata root directory containing <locale>/metadata/ folders (defaults to $STORE_ASSETS_PATH/google/, or ~/.appitool/assets/<package-name>/google/ when unset).")
    var path: String?

    func execute() async throws {
        let packageName = try app.requirePackageName()
        let service = try app.requireService()
        let root = CLIValues.trimmedNonEmpty(path).map(ScreenshotFileResolver.expandPath)
            ?? GoogleMetadataSupport.defaultStoreRoot(packageName: packageName)

        let localeFilter = CLIValues.trimmedNonEmpty(locale)
        let localLocales = StoreMetadataFiles.locales(storeRoot: root, localeFilter: localeFilter)
        // App-level contact details are uploaded only without --locale.
        let includeStore = localeFilter == nil && StoreMetadataFiles.hasStoreDirectory(storeRoot: root)
        guard !localLocales.isEmpty || includeStore else {
            throw CommandError(
                "No <locale>/metadata/ or metadata/ folders found under \(root.path)\(locale.map { " for '\($0)'" } ?? "").",
                hint: "Run 'appitool google metadata download' first."
            )
        }

        // Read, plan, and write in one edit: the values compared are the ones the patches apply to, and the edit is
        // committed only when there is something to write (dry runs, no-change runs, and errors discard it).
        Log("🔍 Fetching Google Play store listings for '\(packageName)'...".dim)
        let outcome = try await service.withEditSession(
            packageName: packageName,
            validateOnly: validateOnly,
            changesNotSentForReview: changesNotSentForReview ? true : nil,
            operation: { editId in
                try await upload(service: service, packageName: packageName, editId: editId, root: root, localLocales: localLocales, includeStore: includeStore)
            },
            shouldCommit: { $0.isApplied }
        )

        switch outcome {
        case .unchanged:
            Log("  No changes — Google Play already matches the local files.".dim + "\n")
        case .dryRun:
            Log("\n🟡 [Dry Run] No changes were made.".yellow.bold + "\n")
        case .applied(let summary):
            Log(validateOnly
                ? "\n🟢 Google Play listing changes validated (edit discarded without commit).".green.bold + "\n"
                : "\n🟢 Google Play listing changes committed: \(summary).".green.bold + "\n")
        }
    }

    /// Result of planning (and applying) changes inside the edit; only `.applied` commits it.
    enum Outcome: Equatable {
        case unchanged
        case dryRun
        case applied(summary: String)

        var isApplied: Bool {
            if case .applied = self { return true }
            return false
        }
    }

    /// Diffs local files against the listings and app details of `editId` and, unless this is a dry run, creates any
    /// missing listings and patches the changed fields into the same edit.
    private func upload(
        service: GooglePlayService,
        packageName: String,
        editId: String,
        root: URL,
        localLocales: [String],
        includeStore: Bool
    ) async throws -> Outcome {
        let listings = try await service.listListings(packageName: packageName, editId: editId)
        let hasMissingLocales = localLocales.contains { code in
            !listings.contains { $0.language.caseInsensitiveCompare(code) == .orderedSame }
        }
        let details = (includeStore || hasMissingLocales)
            ? try await service.fetchAppDetails(packageName: packageName, editId: editId)
            : nil

        let fields = GoogleMetadataField.allCases.map(\.field)
        var changes: [StoreMetadataChange] = []
        var newListings: [GooglePlayListing] = []
        var errors: [String] = []

        if includeStore, let details {
            let storeFields = GoogleStoreField.allCases.map(\.field)
            let local = try StoreMetadataFiles.read(directory: StoreMetadataFiles.storeDirectory(storeRoot: root), fields: storeFields)
            changes += StoreMetadataFiles.diff(locale: StoreMetadataFiles.appLevelLabel, fields: storeFields, local: local, remote: details.metadataValues)
        }
        for code in localLocales {
            let local = try StoreMetadataFiles.read(directory: StoreMetadataFiles.directory(storeRoot: root, locale: code), fields: fields)
            errors += StoreMetadataFiles.lengthErrors(locale: code, fields: fields, local: local)
            if let listing = listings.first(where: { $0.language.caseInsensitiveCompare(code) == .orderedSame }) {
                changes += StoreMetadataFiles.diff(locale: listing.language, fields: fields, local: local, remote: listing.metadataValues)
            } else if !Self.isLanguageTag(code) {
                errors.append("[\(code)] is not a valid BCP-47 language code (e.g. en-US, tr-TR, fr-FR).")
            } else {
                do {
                    let built = try GoogleLocaleSupport.buildNewListing(
                        language: code,
                        localValues: local,
                        existingListings: listings,
                        defaultLanguage: details?.defaultLanguage
                    )
                    newListings.append(built)
                    changes += StoreMetadataFiles.diff(locale: code, fields: fields, local: local, remote: [:])
                } catch let error as CommandError {
                    errors.append(error.message)
                }
            }
        }
        errors += Self.valueErrors(changes)
        guard errors.isEmpty else {
            throw CommandError("Metadata upload aborted before making changes:\n" + errors.map { "  • \($0)" }.joined(separator: "\n"))
        }

        Log("\n🔄 Google Play listing changes for \(packageName):".bold)
        guard !changes.isEmpty || !newListings.isEmpty else { return .unchanged }
        for listing in newListings {
            Log("  [\(listing.language)] ".cyan + "+ create store listing".green)
        }
        for change in changes {
            Log("  [\(change.locale)] ".cyan + StoreMetadataFiles.describe(change))
        }
        guard !dryRun else { return .dryRun }

        let appLevel = changes.filter { $0.locale == StoreMetadataFiles.appLevelLabel }
        if !appLevel.isEmpty {
            try await service.patchAppDetails(packageName: packageName, editId: editId, changes: GooglePlayAppDetails.changes(from: appLevel))
            Log("  ✅ [app] updated \(appLevel.count) field(s)".green)
        }
        let createdCodes = Set(newListings.map { $0.language.lowercased() })
        for listing in newListings {
            try await service.updateListing(packageName: packageName, editId: editId, listing: listing)
            let count = changes.filter { $0.locale == listing.language }.count
            Log("  ✅ [\(listing.language)] created store listing (\(count) field(s))".green)
        }
        let updatedLanguages = Array(Set(changes.map(\.locale)))
            .filter { $0 != StoreMetadataFiles.appLevelLabel && !createdCodes.contains($0.lowercased()) }
            .sorted()
        for language in updatedLanguages {
            try await service.patchListing(
                packageName: packageName,
                editId: editId,
                changes: Self.listingChanges(language: language, changes: changes)
            )
            Log("  ✅ [\(language)] updated \(changes.filter { $0.locale == language }.count) field(s)".green)
        }
        let totalLanguages = newListings.count + updatedLanguages.count
        let createdSuffix = newListings.isEmpty ? "" : ", \(newListings.count) created"
        return .applied(summary: "\(changes.count) field(s) (\(totalLanguages) language(s)\(createdSuffix)\(appLevel.isEmpty ? "" : " + app details"))")
    }

    /// Format errors for changed values (`contact_email`, `contact_website`, `default_language`, `video`).
    /// Only changed values are checked, so values that already exist on Google Play never block an upload.
    static func valueErrors(_ changes: [StoreMetadataChange]) -> [String] {
        let urlKeys: Set = [GoogleStoreField.contactWebsite.rawValue, GoogleMetadataField.video.rawValue]
        let emailKeys: Set = [GoogleStoreField.contactEmail.rawValue]
        return changes.compactMap { change in
            if let error = StoreMetadataFiles.formatError(change, urlKeys: urlKeys, emailKeys: emailKeys) {
                return error
            }
            if change.field.key == GoogleStoreField.defaultLanguage.rawValue, !isLanguageTag(change.local) {
                return "[\(change.locale)] \(change.field.key).txt: '\(change.local)' is not a BCP-47 language code (e.g. en-US, fr-FR)."
            }
            return nil
        }
    }

    /// A BCP-47 language tag: a 2–3 letter language plus optional subtags (e.g. `en-US`, `fil`, `es-419`, `zh-Hant-TW`).
    static func isLanguageTag(_ value: String) -> Bool {
        value.wholeMatch(of: /[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8})*/) != nil
    }

    /// The patch body for one language: only changed fields are set.
    static func listingChanges(language: String, changes: [StoreMetadataChange]) -> GooglePlayListing {
        let values = Dictionary(changes.filter { $0.locale == language }.map { ($0.field.key, $0.local) }, uniquingKeysWith: { first, _ in first })
        return GooglePlayListing(
            language: language,
            title: values[GoogleMetadataField.title.rawValue],
            shortDescription: values[GoogleMetadataField.shortDescription.rawValue],
            fullDescription: values[GoogleMetadataField.fullDescription.rawValue],
            video: values[GoogleMetadataField.video.rawValue]
        )
    }
}
