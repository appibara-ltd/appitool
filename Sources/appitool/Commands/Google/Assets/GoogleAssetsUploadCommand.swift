import ArgumentParser
import Foundation
import GoogleServices
import Rainbow

struct GoogleAssetsUploadCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "upload",
        abstract: "Uploads store screenshots or graphics to Google Play Console from files, directories, or ~/.appitool/assets/<package>/google/."
    )

    @OptionGroup
    var app: GooglePlayAppOptions

    @Option(name: .long, help: "BCP-47 language code (e.g. en-US, tr-TR). Required for flat files; optional filter for directory trees.")
    var locale: String?

    @Option(name: .shortAndLong, help: "Image type (e.g. phone, tablet7, tablet10, tv, wear, icon, feature-graphic, tv-banner). Defaults to phone for flat files; optional filter for directory trees.")
    var type: String?

    @Flag(name: .long, help: "Delete existing images in each target slot before uploading (writes a sync manifest for directory trees).")
    var replace: Bool = false

    @Flag(name: .long, help: "Mirror <locale>/<type>/ folders using their .appitool-manifest.json in a single edit: upload new and edited files, delete images of removed files, and apply file-name order.")
    var sync: Bool = false

    @Flag(name: .long, help: "Validate the edit session without committing changes.")
    var validateOnly: Bool = false

    @Flag(name: .long, help: "Commit changes without automatically sending them for review.")
    var changesNotSentForReview: Bool = false

    @Flag(name: .long, help: "Validate files and preview upload without contacting Google Play.")
    var dryRun: Bool = false

    @Option(name: [.customShort("f"), .customLong("file")], help: "Image file, directory, or <locale>/<type>/ tree. Repeatable (defaults to $STORE_ASSETS_PATH/google/, or ~/.appitool/assets/<package>/google/ when unset).")
    var paths: [String] = []

    func validate() throws {
        if sync && replace {
            throw ValidationError("Cannot combine --sync with --replace.")
        }
    }

    func execute() async throws {
        let packageName = try app.requirePackageName()

        let (sourceRoot, batches) = try ScreenshotFileResolver.resolveUploadBatches(
            paths: paths,
            defaultDirectory: { AppitoolPaths.assetsDirectory(project: packageName, store: "google") },
            localeFilter: locale,
            typeFilter: type,
            defaultFlatType: .phoneScreenshots,
            storeDisplayName: "Google Play",
            downloadHintCommand: "appitool google assets download",
            parseType: GooglePlayImageType.parse
        )

        let totalFiles = batches.reduce(0) { $0 + $1.files.count }

        if sync {
            guard let sourceRoot else {
                throw CommandError(
                    "--sync requires a <locale>/<type>/ directory tree (the default ~/.appitool/assets/<package>/google/ or a tree path), not explicit files or a flat folder."
                )
            }
            Log("   Source root: \(sourceRoot.path)".dim)
            let summary = try await GooglePlayImageSyncTask(
                service: try app.requireService(),
                packageName: packageName,
                batches: batches,
                sourceRoot: sourceRoot,
                dryRun: dryRun,
                validateOnly: validateOnly,
                changesNotSentForReview: changesNotSentForReview
            ).run()
            if !dryRun && (summary.uploaded > 0 || summary.deleted > 0) {
                Log(validateOnly
                    ? "\n🟢 Google Play image sync validated successfully (edit discarded without commit).".green.bold
                    : "\n🟢 Google Play image sync committed successfully!".green.bold)
                Log("  • Slots Changed: ".cyan + "\(summary.slotsChanged) of \(batches.count)")
                Log("  • Uploaded:      ".cyan + "\(summary.uploaded)")
                Log("  • Deleted:       ".cyan + "\(summary.deleted)\n")
            }
            return
        }

        if dryRun {
            Log("\n🟡 [Dry Run] Google Play Visual Upload Preview".yellow.bold)
            Log("  • Package:       ".cyan + packageName)
            if let sourceRoot {
                Log("  • Source Root:   ".cyan + sourceRoot.path)
            }
            Log("  • Replace:       ".cyan + "\(replace)")
            Log("  • Validate Only: ".cyan + "\(validateOnly)")
            Log("  • Plan:          ".cyan + "\(totalFiles) image(s) across \(batches.count) slot(s)")
            for batch in batches {
                Log("  • [\(batch.locale) | \(batch.type.cliKey) (\(batch.type.rawValue))] (\(batch.files.count) file(s))".bold)
                for file in batch.files {
                    Log("    - \(file.lastPathComponent) (\(file.path))".dim)
                }
            }
            Log("")
            return
        }

        let service = try app.requireService()
        let actionVerb = validateOnly ? "Validating" : "Uploading"
        Log("📤 \(actionVerb) \(totalFiles) image(s) across \(batches.count) slot(s) in Google Play Console (\(packageName))...".dim)

        struct UploadedItem {
            let locale: String
            let imageType: GooglePlayImageType
            let url: URL
            let image: GooglePlayImage
        }

        let (deletedCount, uploaded): (Int, [UploadedItem]) = try await service.withEditSession(
            packageName: packageName,
            commit: true,
            validateOnly: validateOnly,
            changesNotSentForReview: changesNotSentForReview ? true : nil
        ) { editId in
            var listings = try await service.listListings(packageName: packageName, editId: editId)
            var existingByLower = Dictionary(listings.map { ($0.language.lowercased(), $0.language) }, uniquingKeysWith: { first, _ in first })

            var missingLocales: [String] = []
            var seenMissing: Set<String> = []
            for batch in batches {
                let lower = batch.locale.lowercased()
                if existingByLower[lower] == nil, seenMissing.insert(lower).inserted {
                    missingLocales.append(batch.locale)
                }
            }

            if !missingLocales.isEmpty {
                let details = try await service.fetchAppDetails(packageName: packageName, editId: editId)
                for missingLocale in missingLocales {
                    guard GoogleMetadataUploadCommand.isLanguageTag(missingLocale) else {
                        throw CommandError("'\(missingLocale)' is not a valid BCP-47 language code (e.g. en-US, tr-TR, fr-FR).")
                    }
                    let localMeta = GoogleLocaleSupport.readLocalMetadataValues(sourceRoot: sourceRoot, locale: missingLocale)
                    let newListing = try GoogleLocaleSupport.buildNewListing(
                        language: missingLocale,
                        localValues: localMeta,
                        existingListings: listings,
                        defaultLanguage: details.defaultLanguage
                    )
                    Log("🆕 Creating missing Google Play store listing '\(missingLocale)'...".dim)
                    let created = try await service.updateListing(packageName: packageName, editId: editId, listing: newListing)
                    listings.append(created)
                    existingByLower[created.language.lowercased()] = created.language
                    Log("  ✅ Created store listing '\(created.language)'".green)
                }
            }

            var removed = 0
            var results: [UploadedItem] = []
            var upload = GooglePlayImageUpload(service: service, packageName: packageName, editId: editId, total: totalFiles)

            for batch in batches {
                let language = existingByLower[batch.locale.lowercased()] ?? batch.locale
                if replace {
                    let deleted = try await service.deleteAllImages(
                        packageName: packageName,
                        editId: editId,
                        language: language,
                        imageType: batch.type
                    )
                    removed += deleted.count
                    if !deleted.isEmpty {
                        let label = GooglePlayImageUpload.label(language: language, imageType: batch.type)
                        Log("🚮 Removed \(deleted.count) existing image(s) in \(label)".dim)
                    }
                }

                for file in batch.files {
                    let img = try await upload.upload(file, language: language, imageType: batch.type)
                    results.append(UploadedItem(locale: language, imageType: batch.type, url: file, image: img))
                }
            }
            GooglePlayImageUpload.logFinishing(validateOnly: validateOnly)
            return (removed, results)
        }

        // After a committed --replace, each tree folder mirrors its slot exactly; record manifests for `--sync`.
        if replace && sourceRoot != nil && !validateOnly {
            for batch in batches {
                guard let directory = batch.files.first?.deletingLastPathComponent() else { continue }
                let slotItems = uploaded.filter { $0.locale.caseInsensitiveCompare(batch.locale) == .orderedSame && $0.imageType == batch.type }
                let resolvedLocale = slotItems.first?.locale ?? batch.locale
                try ScreenshotManifest(
                    store: "google",
                    locale: resolvedLocale,
                    type: batch.type.cliKey,
                    remoteSetId: GooglePlayImageSyncTask.slotKey(language: resolvedLocale, imageType: batch.type),
                    entries: try slotItems.map {
                        .init(
                            file: $0.url.lastPathComponent,
                            remoteId: $0.image.id,
                            sha256: try ScreenshotManifest.sha256(of: $0.url),
                            remoteSha256: $0.image.sha256
                        )
                    }
                ).write(to: directory)
            }
        }

        if validateOnly {
            Log("\n🟢 Google Play image upload validated successfully (edit discarded without commit).".green.bold)
        } else {
            Log("\n🟢 Google Play image upload committed successfully!".green.bold)
        }
        if let sourceRoot {
            Log("  • Source Root:  ".cyan + sourceRoot.path)
        }
        Log("  • Slots Updated: ".cyan + "\(batches.count)")
        if replace {
            Log("  • Replaced existing image(s): ".cyan + "\(deletedCount)")
        }
        Log("  • Uploaded:     ".cyan + "\(uploaded.count) image(s)")
        Log("")
    }
}
