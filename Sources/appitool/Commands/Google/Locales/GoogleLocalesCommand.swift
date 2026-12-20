import ArgumentParser
import Foundation
import GoogleServices
import Rainbow

/// Manages Google Play store listing languages (locales).
struct GoogleLocalesCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "locales",
        abstract: "List, add, and remove Google Play store listing languages.",
        subcommands: [
            GoogleLocalesListCommand.self,
            GoogleLocalesCreateCommand.self,
            GoogleLocalesDeleteCommand.self,
        ]
    )
}

// MARK: - List

struct GoogleLocalesListCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "Lists Google Play store listing languages."
    )

    @OptionGroup
    var app: GooglePlayAppOptions

    func execute() async throws {
        let packageName = try app.requirePackageName()
        let service = try app.requireService()
        Log("🔍 Fetching Google Play store listings for '\(packageName)'...".dim)
        let fetched = try await GoogleMetadataSupport.fetch(service: service, packageName: packageName, includeDetails: true)
        let listings = fetched.listings.sorted { $0.language < $1.language }
        if listings.isEmpty {
            Log("🟡 No store listing languages found for '\(packageName)'.".yellow)
            return
        }

        let defaultLang = fetched.details?.defaultLanguage
        Log("\n🌐 Google Play store languages (\(listings.count)) for \(packageName):".bold)
        for listing in listings {
            let isDefault = defaultLang.map { $0.caseInsensitiveCompare(listing.language) == .orderedSame } ?? false
            let defaultTag = isDefault ? " [default]".green : ""
            let titleTag = CLIValues.trimmedNonEmpty(listing.title).map { " — \($0)".dim } ?? ""
            Log("  • \(listing.language)".cyan.bold + defaultTag + titleTag)
        }
        Log("")
    }
}

// MARK: - Create

struct GoogleLocalesCreateCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "create",
        abstract: "Adds a new store listing language to Google Play (copies missing required text fields from the default language)."
    )

    @OptionGroup
    var app: GooglePlayAppOptions

    @Option(name: .long, help: "BCP-47 language code to add (e.g. tr-TR, de-DE, fr-FR).")
    var locale: String

    @Option(name: .long, help: "Localized app title (max 30 characters; defaults to the default language listing's title).")
    var title: String?

    @Option(name: .long, help: "Localized short description (max 80 characters; defaults to the default language listing's short description).")
    var shortDescription: String?

    @Option(name: .long, help: "Localized full description (max 4000 characters; defaults to the default language listing's full description).")
    var fullDescription: String?

    @Flag(name: .long, help: "Validate the edit session without committing changes.")
    var validateOnly: Bool = false

    @Flag(name: .long, help: "Commit changes without automatically sending them for review.")
    var changesNotSentForReview: Bool = false

    @Flag(name: .long, help: "Preview the listing that would be created without modifying Google Play.")
    var dryRun: Bool = false

    func validate() throws {
        let trimmed = locale.trimmingCharacters(in: .whitespacesAndNewlines)
        guard GoogleMetadataUploadCommand.isLanguageTag(trimmed) else {
            throw ValidationError("--locale '\(locale)' is not a valid BCP-47 language code (e.g. en-US, tr-TR, fr-FR).")
        }
    }

    func execute() async throws {
        let packageName = try app.requirePackageName()
        let service = try app.requireService()
        let targetLocale = locale.trimmingCharacters(in: .whitespacesAndNewlines)

        var overrides: [String: String] = [:]
        if let v = CLIValues.trimmedNonEmpty(title) { overrides[GoogleMetadataField.title.rawValue] = v }
        if let v = CLIValues.trimmedNonEmpty(shortDescription) { overrides[GoogleMetadataField.shortDescription.rawValue] = v }
        if let v = CLIValues.trimmedNonEmpty(fullDescription) { overrides[GoogleMetadataField.fullDescription.rawValue] = v }
        let lengthErrors = StoreMetadataFiles.lengthErrors(
            locale: targetLocale,
            fields: GoogleMetadataField.allCases.map(\.field),
            local: overrides
        )
        guard lengthErrors.isEmpty else {
            throw CommandError("Cannot create locale '\(targetLocale)':\n" + lengthErrors.map { "  • \($0)" }.joined(separator: "\n"))
        }

        enum Result {
            case alreadyExists(String)
            case dryRun(GooglePlayListing)
            case created(GooglePlayListing)

            var shouldCommit: Bool {
                if case .created = self { return true }
                return false
            }
        }

        Log("🔍 Fetching Google Play store listings for '\(packageName)'...".dim)
        let result: Result = try await service.withEditSession(
            packageName: packageName,
            validateOnly: validateOnly,
            changesNotSentForReview: changesNotSentForReview ? true : nil,
            operation: { editId in
                let listings = try await service.listListings(packageName: packageName, editId: editId)
                if let existing = listings.first(where: { $0.language.caseInsensitiveCompare(targetLocale) == .orderedSame }) {
                    return .alreadyExists(existing.language)
                }
                let details = try await service.fetchAppDetails(packageName: packageName, editId: editId)
                let newListing = try GoogleLocaleSupport.buildNewListing(
                    language: targetLocale,
                    localValues: overrides,
                    existingListings: listings,
                    defaultLanguage: details.defaultLanguage
                )
                if dryRun {
                    return .dryRun(newListing)
                }
                Log("🆕 Creating Google Play store listing '\(targetLocale)'...".dim)
                let created = try await service.updateListing(packageName: packageName, editId: editId, listing: newListing)
                return .created(created)
            },
            shouldCommit: { $0.shouldCommit }
        )

        switch result {
        case .alreadyExists(let existing):
            Log("🟢 Locale '\(existing)' already exists in Google Play.".green)
        case .dryRun(let listing):
            Log("🟡 [Dry Run] Would create Google Play store listing '\(listing.language)' (title: \"\(listing.title ?? "")\").".yellow)
        case .created(let listing):
            if validateOnly {
                Log("🟢 Validated creation of Google Play locale '\(listing.language)' (edit discarded without commit).".green.bold)
            } else {
                Log("🟢 Added Google Play locale '\(listing.language)'.".green.bold)
            }
        }
    }
}

// MARK: - Delete

struct GoogleLocalesDeleteCommand: DestructiveCommand {
    static let configuration = CommandConfiguration(
        commandName: "delete",
        abstract: "Removes a store listing language from Google Play."
    )

    var destructiveCommandDescription: String { "google locales delete" }

    @OptionGroup
    var app: GooglePlayAppOptions

    @OptionGroup
    var ciOptions: GlobalCIOptions

    @Option(name: .long, help: "BCP-47 language code to remove (e.g. tr-TR, de-DE).")
    var locale: String

    @Flag(name: .long, help: "Validate the edit session without committing changes.")
    var validateOnly: Bool = false

    @Flag(name: .long, help: "Commit changes without automatically sending them for review.")
    var changesNotSentForReview: Bool = false

    @Flag(name: .long, help: "Show which listing would be deleted without modifying Google Play.")
    var dryRun: Bool = false

    func validate() throws {
        guard CLIValues.trimmedNonEmpty(locale) != nil else {
            throw ValidationError("--locale cannot be empty.")
        }
    }

    func execute() async throws {
        let packageName = try app.requirePackageName()
        let service = try app.requireService()
        let targetLocale = locale.trimmingCharacters(in: .whitespacesAndNewlines)

        enum Result {
            case notFound
            case dryRun(String)
            case deleted(String)

            var shouldCommit: Bool {
                if case .deleted = self { return true }
                return false
            }
        }

        Log("🔍 Fetching Google Play store listings for '\(packageName)'...".dim)
        let result: Result = try await service.withEditSession(
            packageName: packageName,
            validateOnly: validateOnly,
            changesNotSentForReview: changesNotSentForReview ? true : nil,
            operation: { editId in
                let listings = try await service.listListings(packageName: packageName, editId: editId)
                guard let matched = listings.first(where: { $0.language.caseInsensitiveCompare(targetLocale) == .orderedSame }) else {
                    return .notFound
                }
                let details = try await service.fetchAppDetails(packageName: packageName, editId: editId)
                if let defaultLang = details.defaultLanguage,
                   defaultLang.caseInsensitiveCompare(matched.language) == .orderedSame {
                    throw CommandError(
                        "Cannot delete the default language '\(matched.language)'.",
                        hint: "Change default_language before removing this locale."
                    )
                }
                if dryRun {
                    return .dryRun(matched.language)
                }
                Log("🚮 Deleting Google Play store listing '\(matched.language)'...".dim)
                try await service.deleteListing(packageName: packageName, editId: editId, language: matched.language)
                return .deleted(matched.language)
            },
            shouldCommit: { $0.shouldCommit }
        )

        switch result {
        case .notFound:
            Log("🟡 Locale '\(targetLocale)' was not found in Google Play.".yellow)
        case .dryRun(let language):
            Log("🟡 [Dry Run] Would delete Google Play store listing '\(language)'.".yellow)
        case .deleted(let language):
            if validateOnly {
                Log("🟢 Validated deletion of Google Play locale '\(language)' (edit discarded without commit).".green.bold)
            } else {
                Log("🟢 Deleted Google Play locale '\(language)'.".green.bold)
            }
        }
    }
}

// MARK: - Shared Helpers

enum GoogleLocaleSupport {
    /// Picks the default language listing (or the first existing listing) to supply required text fields for a new locale.
    static func fallbackListing(from listings: [GooglePlayListing], defaultLanguage: String?) -> GooglePlayListing? {
        if let defaultLanguage,
           let match = listings.first(where: { $0.language.caseInsensitiveCompare(defaultLanguage) == .orderedSame }) {
            return match
        }
        return listings.first
    }

    /// Builds a complete `GooglePlayListing` for a newly added language, filling any missing required fields
    /// (`title`, `shortDescription`, `fullDescription`) from the default language listing.
    static func buildNewListing(
        language: String,
        localValues: [String: String],
        existingListings: [GooglePlayListing],
        defaultLanguage: String?
    ) throws -> GooglePlayListing {
        let fallback = fallbackListing(from: existingListings, defaultLanguage: defaultLanguage)
        let title = CLIValues.trimmedNonEmpty(localValues[GoogleMetadataField.title.rawValue])
            ?? CLIValues.trimmedNonEmpty(fallback?.title)
        let shortDesc = CLIValues.trimmedNonEmpty(localValues[GoogleMetadataField.shortDescription.rawValue])
            ?? CLIValues.trimmedNonEmpty(fallback?.shortDescription)
        let fullDesc = CLIValues.trimmedNonEmpty(localValues[GoogleMetadataField.fullDescription.rawValue])
            ?? CLIValues.trimmedNonEmpty(fallback?.fullDescription)
        let video = CLIValues.trimmedNonEmpty(localValues[GoogleMetadataField.video.rawValue])

        var missing: [String] = []
        if title == nil { missing.append("title") }
        if shortDesc == nil { missing.append("short_description") }
        if fullDesc == nil { missing.append("full_description") }
        guard missing.isEmpty else {
            throw CommandError(
                "Cannot create Google Play listing '\(language)': missing required field(s): \(missing.joined(separator: ", ")).",
                hint: "Provide them via local <locale>/metadata/*.txt files or CLI options (--title, --short-description, --full-description)."
            )
        }
        return GooglePlayListing(
            language: language,
            title: title,
            shortDescription: shortDesc,
            fullDescription: fullDesc,
            video: video
        )
    }

    /// Reads local metadata files from `<sourceRoot>/<locale>/metadata/` when present (ignores read errors).
    static func readLocalMetadataValues(sourceRoot: URL?, locale: String) -> [String: String] {
        guard let sourceRoot else { return [:] }
        let dir = StoreMetadataFiles.directory(storeRoot: sourceRoot, locale: locale)
        return (try? StoreMetadataFiles.read(directory: dir, fields: GoogleMetadataField.allCases.map(\.field))) ?? [:]
    }
}
