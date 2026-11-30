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

    /// Diffs local files against the listings and app details of `editId` and, unless this is a dry run, patches the
    /// changed fields into the same edit.
    private func upload(
        service: GooglePlayService,
        packageName: String,
        editId: String,
        root: URL,
        localLocales: [String],
        includeStore: Bool
    ) async throws -> Outcome {
        let listings = try await service.listListings(packageName: packageName, editId: editId)
        let fields = GoogleMetadataField.allCases.map(\.field)
        var changes: [StoreMetadataChange] = []
        var errors: [String] = []

        if includeStore {
            let storeFields = GoogleStoreField.allCases.map(\.field)
            let local = try StoreMetadataFiles.read(directory: StoreMetadataFiles.storeDirectory(storeRoot: root), fields: storeFields)
            let details = try await service.fetchAppDetails(packageName: packageName, editId: editId)
            changes += StoreMetadataFiles.diff(locale: StoreMetadataFiles.appLevelLabel, fields: storeFields, local: local, remote: details.metadataValues)
        }
        for code in localLocales {
            guard let listing = listings.first(where: { $0.language.caseInsensitiveCompare(code) == .orderedSame }) else {
                Log("🟡 [\(code)] has no Google Play store listing; skipped (add the language in Play Console first).".yellow)
                continue
            }
            let local = try StoreMetadataFiles.read(directory: StoreMetadataFiles.directory(storeRoot: root, locale: code), fields: fields)
            errors += StoreMetadataFiles.lengthErrors(locale: code, fields: fields, local: local)
            changes += StoreMetadataFiles.diff(locale: listing.language, fields: fields, local: local, remote: listing.metadataValues)
        }
        errors += Self.valueErrors(changes)
        guard errors.isEmpty else {
            throw CommandError("Metadata upload aborted before making changes:\n" + errors.map { "  • \($0)" }.joined(separator: "\n"))
        }

        Log("\n🔄 Google Play listing changes for \(packageName):".bold)
        guard !changes.isEmpty else { return .unchanged }
        for change in changes {
            Log("  [\(change.locale)] ".cyan + StoreMetadataFiles.describe(change))
        }
        guard !dryRun else { return .dryRun }

        let appLevel = changes.filter { $0.locale == StoreMetadataFiles.appLevelLabel }
        if !appLevel.isEmpty {
            try await service.patchAppDetails(packageName: packageName, editId: editId, changes: GooglePlayAppDetails.changes(from: appLevel))
            Log("  ✔ [app] updated \(appLevel.count) field(s)".green)
        }
        let languages = Array(Set(changes.map(\.locale))).filter { $0 != StoreMetadataFiles.appLevelLabel }.sorted()
        for language in languages {
            try await service.patchListing(
                packageName: packageName,
                editId: editId,
                changes: Self.listingChanges(language: language, changes: changes)
            )
            Log("  ✔ [\(language)] updated \(changes.filter { $0.locale == language }.count) field(s)".green)
        }
        return .applied(summary: "\(changes.count) field(s) (\(languages.count) language(s)\(appLevel.isEmpty ? "" : " + app details"))")
    }

    /// Format errors for changed values (`contact_email`, `contact_website`, `default_language`, `video`).
    /// Only changed values are checked, so values that already exist on Google Play never block an upload.
    static func valueErrors(_ changes: [StoreMetadataChange]) -> [String] {
        changes.compactMap { change in
            let value = change.local
            let label = "[\(change.locale)] \(change.field.key).txt"
            let isAppLevel = change.locale == StoreMetadataFiles.appLevelLabel
            switch change.field.key {
            case GoogleStoreField.contactEmail.rawValue where isAppLevel:
                return isEmailAddress(value) ? nil : "\(label): '\(value)' is not an email address."
            case GoogleStoreField.contactWebsite.rawValue where isAppLevel:
                return isWebURL(value) ? nil : "\(label): '\(value)' is not an http(s) URL."
            case GoogleStoreField.defaultLanguage.rawValue where isAppLevel:
                return isLanguageTag(value) ? nil : "\(label): '\(value)' is not a BCP-47 language code (e.g. en-US, fr-FR)."
            case GoogleMetadataField.video.rawValue where !isAppLevel:
                return isWebURL(value) ? nil : "\(label): '\(value)' is not an http(s) URL."
            default:
                return nil
            }
        }
    }

    /// One `@`, no whitespace, and a dot in the domain (e.g. `support@example.com`).
    static func isEmailAddress(_ value: String) -> Bool {
        value.wholeMatch(of: /[^@\s]+@[^@\s]+\.[^@\s]+/) != nil
    }

    /// An absolute `http` or `https` URL with a host.
    static func isWebURL(_ value: String) -> Bool {
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(), let host = url.host, !host.isEmpty else {
            return false
        }
        return scheme == "http" || scheme == "https"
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
