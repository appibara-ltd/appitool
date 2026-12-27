import ArgumentParser
import Foundation
import AppStoreConnectAPI
import AppleServices
import Rainbow

struct AppleAssetsUploadCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "upload",
        abstract: "Uploads screenshots, product page header, and search results images from files, directories, or ~/.appitool/assets/<project>/apple/."
    )

    @OptionGroup
    var app: AppleAssetAppOptions

    @OptionGroup
    var page: AppleAssetPageOptions

    @Option(name: .long, help: "App Store localization locale (e.g. en-US, tr). Required for flat files; optional filter for directory trees.")
    var locale: String?

    @Option(name: .shortAndLong, help: "Type: screenshot display type (e.g. iphone-67, APP_IPHONE_67), header, or search. Required for flat files; optional filter for directory trees.")
    var type: String?

    @Flag(name: .long, help: "Delete existing screenshots in each target set before uploading (writes a sync manifest for directory trees). Header/search slots are always replaced.")
    var replace: Bool = false

    @Flag(name: .long, help: "After all uploads, remove the product page's screenshots whose <locale>/<type>/ is not in the folder (requires --product-page and --replace).")
    var prune: Bool = false

    @Flag(name: .long, help: "Mirror <locale>/<type>/ folders using their .appitool-manifest.json: upload new and edited files, delete screenshots of removed files, and apply file-name order.")
    var sync: Bool = false

    @Flag(name: .long, help: "Place one header or search image file on every localization of the version (requires a file and -t header|search).")
    var allLocales: Bool = false

    @Flag(name: .long, inversion: .prefixedNo, help: "Wait for App Store Connect to finish processing each uploaded image (--wait-processing / --no-wait-processing).")
    var waitProcessing: Bool = true

    @Flag(name: .long, help: "Preview without changing anything: offline for app versions, reading from App Store Connect with --product-page or --sync.")
    var dryRun: Bool = false

    @Option(name: [.customShort("f"), .customLong("file")], help: "Image file, directory, or <locale>/<type>/ tree. Repeatable (defaults to $STORE_ASSETS_PATH/apple/, or ~/.appitool/assets/<project>/apple/ when unset; apple-product-pages/<page id>/ with --product-page).")
    var paths: [String] = []

    typealias DisplayType = AppleScreenshotSlot
    typealias Language = AppleAssetTarget.Language

    /// A header / search results slot: one file for one localization (`nil` locale = every localization).
    struct CreativeSlot {
        let locale: String?
        let type: CreativeAssetType
        let file: URL
    }

    func validate() throws {
        if sync && replace {
            throw ValidationError("Cannot combine --sync with --replace.")
        }
        try page.validate(with: app)
        if page.value != nil && allLocales {
            throw ValidationError("Cannot combine --product-page with --all-locales.")
        }
        if prune {
            guard page.value != nil && replace else {
                throw ValidationError("--prune requires --product-page and --replace.")
            }
            guard locale == nil && type == nil else {
                throw ValidationError("Cannot combine --prune with --locale or --type: it compares the page with the whole folder.")
            }
        }
        if allLocales {
            if sync {
                throw ValidationError("Cannot combine --all-locales with --sync.")
            }
            if CLIValues.trimmedNonEmpty(locale) != nil {
                throw ValidationError("Cannot combine --all-locales with --locale.")
            }
            guard let rawType = CLIValues.trimmedNonEmpty(type), CreativeAssetType.parseIfCreative(rawType) != nil, !paths.isEmpty else {
                throw ValidationError("--all-locales requires an image file and -t header or -t search.")
            }
        }
    }

    func execute() async throws {
        let parsedPlatform = try app.parsedPlatform()
        let candidate = await app.resolveBundleIdOrAppId()

        // A product page is resolved first: its default folder is named after its ID.
        var pageContext: (service: AppStoreService, appId: String, target: AppleAssetTarget)?
        if page.value != nil {
            let service = try app.requireService()
            let appId = try await AppleAssetAppOptions.resolveAppId(candidate, service: service)
            pageContext = (service, appId, try await page.resolveTarget(app: app, service: service, appId: appId, requireEditable: true))
        }
        let productPage = pageContext?.target.productPage

        // 1. Resolve local files.
        var sourceRoot: URL?
        var screenshotBatches: [ScreenshotUploadBatch<DisplayType>] = []
        var creativeSlots: [CreativeSlot] = []

        if allLocales {
            let files = try ScreenshotFileResolver.resolveImageFiles(from: paths)
            guard files.count == 1, let creativeType = CreativeAssetType.parseIfCreative(type ?? "") else {
                throw CommandError("--all-locales takes exactly one image file (got \(files.count)).")
            }
            creativeSlots = [CreativeSlot(locale: nil, type: creativeType, file: files[0])]
        } else {
            let (root, batches) = try ScreenshotFileResolver.resolveUploadBatches(
                paths: paths,
                defaultDirectory: {
                    if let productPage, let pageContext {
                        return AppitoolPaths.productPageAssetsDirectory(project: candidate.bundleId ?? pageContext.appId, pageId: productPage.id)
                    }
                    if let customRoot = AppitoolPaths.customStoreAssetsRoot() {
                        return AppitoolPaths.assetsDirectory(project: "", store: "apple", customRoot: customRoot)
                    }
                    guard let projectLabel = candidate.bundleId ?? candidate.appId else {
                        throw ValidationError(
                            "Missing App Store Connect App ID or bundle identifier to locate ~/.appitool/assets/<project>/apple/. Provide -b, --bundle-id, --app-id, set APPLE_BUNDLE_ID or STORE_ASSETS_PATH in .env, run inside an Xcode project, or pass paths with -f, --file."
                        )
                    }
                    return AppitoolPaths.assetsDirectory(project: projectLabel, store: "apple")
                },
                localeFilter: locale,
                typeFilter: type,
                defaultFlatType: nil,
                storeDisplayName: "App Store Connect",
                downloadHintCommand: "appitool apple assets download" + (productPage.map { " --product-page \($0.id)" } ?? ""),
                parseType: AppleAssetSlot.parse
            )
            sourceRoot = root
            for batch in batches {
                if productPage != nil && !batch.type.isAllowedOnProductPages {
                    throw CommandError(
                        "Custom product pages can't have '\(batch.type.key)' images: \(batch.files.map(\.path).joined(separator: ", ")).",
                        hint: "They take iPhone and iPad screenshots, header, and search. Nothing was changed."
                    )
                }
                switch batch.type {
                case .screenshot(let slot):
                    guard batch.files.count <= AppleScreenshotSyncTask.maxScreenshotsPerSet else {
                        throw CommandError(
                            "[\(batch.locale) | \(slot.key)] has \(batch.files.count) images; App Store Connect allows at most \(AppleScreenshotSyncTask.maxScreenshotsPerSet) per slot."
                        )
                    }
                    screenshotBatches.append(.init(locale: batch.locale, type: slot, files: batch.files))
                case .creative(let creativeType):
                    guard batch.files.count == 1 else {
                        throw CommandError(
                            "[\(batch.locale) | \(creativeType.rawValue)] has \(batch.files.count) images; header and search slots take exactly one: \(batch.files.map(\.lastPathComponent).joined(separator: ", "))."
                        )
                    }
                    creativeSlots.append(.init(locale: batch.locale, type: creativeType, file: batch.files[0]))
                }
            }
        }

        if sync && sourceRoot == nil {
            throw CommandError(
                "--sync requires a <locale>/<type>/ directory tree (the default ~/.appitool/assets/<project>/apple/ or a tree path), not explicit files or a flat folder."
            )
        }

        if prune && sourceRoot == nil {
            throw CommandError("--prune requires a <locale>/<type>/ directory tree, not explicit files or a flat folder.")
        }

        if dryRun && !sync && pageContext == nil {
            logDryRun(candidate: candidate, platform: parsedPlatform, sourceRoot: sourceRoot, screenshots: screenshotBatches, creative: creativeSlots)
            return
        }

        // 2. Resolve version and languages (app screenshots, and everything on a product page, need an editable version).
        let service: AppStoreService
        let resolvedAppId: String
        let target: AppleAssetTarget
        if let pageContext {
            (service, resolvedAppId, target) = pageContext
        } else {
            service = try app.requireService()
            resolvedAppId = try await app.resolveAppId(service: service)
            target = try await page.resolveTarget(
                app: app, service: service, appId: resolvedAppId, requireEditable: !screenshotBatches.isEmpty
            )
        }

        // Resolve every language, creating missing ones on editable versions.
        var allLanguages = try await target.fetchLanguages(service: service)

        var requestedLocales: [String] = []
        var seenLocales: Set<String> = []
        for code in screenshotBatches.map(\.locale) + creativeSlots.compactMap(\.locale) {
            if seenLocales.insert(code.lowercased()).inserted {
                requestedLocales.append(code)
            }
        }
        let missingLocales = requestedLocales.filter { code in
            !allLanguages.contains { $0.locale.caseInsensitiveCompare(code) == .orderedSame }
        }
        if !missingLocales.isEmpty && dryRun && target.isEditable {
            Log("🟡 [Dry Run] Would create missing App Store localization(s): \(missingLocales.joined(separator: ", ")).".yellow)
        } else if !missingLocales.isEmpty {
            guard target.isEditable else {
                throw CommandError(
                    "Localization(s) \(missingLocales.joined(separator: ", ")) do not exist on version '\(target.label)' [\(target.state)] and cannot be created because the version is not editable.",
                    hint: "Create a new version ('appitool apple versions create') or pass --app-version."
                )
            }
            // Slot limits are checked before the first change; a missing language has no images yet.
            try await checkSlotLimits(screenshotBatches, languages: allLanguages, service: service)
            allLanguages += target.productPage == nil
                ? try await createAppLanguages(missingLocales, target: target, appId: resolvedAppId, sourceRoot: sourceRoot, service: service)
                : try await createPageLanguages(missingLocales, target: target, service: service)
        }

        func optionalLanguage(for locale: String) -> Language? {
            allLanguages.first { $0.locale.caseInsensitiveCompare(locale) == .orderedSame }
        }

        let assetLibraryId = try await service.fetchAssetLibraryId(appId: resolvedAppId)

        if sync {
            let syncScreenshots = screenshotBatches.map { (language: optionalLanguage(for: $0.locale), batch: $0) }
            let syncCreative = creativeSlots.map { slot in (slot, slot.locale.flatMap(optionalLanguage(for:))) }
            try await runSync(
                service: service,
                target: target,
                assetLibraryId: assetLibraryId,
                screenshots: syncScreenshots,
                creative: syncCreative
            )
            if !dryRun { await warnAboutLostPromotionalText(target: target, service: service) }
            return
        }

        // 3. Screenshots: check slot limits for every batch before changing anything.
        let existingBySlot = try await checkSlotLimits(screenshotBatches, languages: allLanguages, service: service)

        // Screenshots of the page that the folder doesn't have.
        let leftovers = target.productPage != nil && replace && sourceRoot != nil && locale == nil && type == nil
            ? try await findLeftovers(languages: allLanguages, batches: screenshotBatches, service: service)
            : []

        if dryRun {
            logPageDryRun(target: target, screenshots: screenshotBatches, existing: existingBySlot, creative: creativeSlots, leftovers: leftovers)
            return
        }

        let resolvedBatches = try screenshotBatches.map {
            (language: try AppleAssetTarget.language($0.locale, in: allLanguages, of: target), batch: $0)
        }
        let resolvedCreative = try creativeSlots.map { slot in
            (slot: slot, languages: try slot.locale.map { [try AppleAssetTarget.language($0, in: allLanguages, of: target)] } ?? allLanguages)
        }

        var totalDeletedCount = 0
        var uploadedScreenshots: [(locale: String, slot: AppleScreenshotSlot, file: URL, id: String)] = []
        for (index, item) in resolvedBatches.enumerated() {
            let (language, batch) = item
            let resolvedLocale = language.locale
            let label = "[\(resolvedLocale) | \(batch.type.key)]"

            let existing = existingBySlot[index]
            if replace, !existing.isEmpty {
                Log("🚮 Removing \(existing.count) existing screenshot(s) in \(label)...".dim)
                for placement in existing {
                    try await service.deletePlacement(id: placement.id)
                    totalDeletedCount += 1
                }
            }

            Log("📤 Uploading \(batch.files.count) screenshot(s) to \(target.label) \(label)...".dim)
            var manifestEntries: [ScreenshotManifest.Entry] = []
            for file in batch.files {
                let placement = try await ScreenshotPlacementOperations.uploadAndPlace(
                    file: file,
                    slot: batch.type,
                    parent: language.parent,
                    assetLibraryId: assetLibraryId,
                    waitProcessing: waitProcessing,
                    service: service
                )
                uploadedScreenshots.append((resolvedLocale, batch.type, file, placement.id))
                Log("  ✅ \(label) \(file.lastPathComponent): Placement \(placement.id) [State: \(placement.state ?? "-")]".green)
                if replace && sourceRoot != nil {
                    manifestEntries.append(.init(file: file.lastPathComponent, remoteId: placement.id, sha256: try ScreenshotManifest.sha256(of: file)))
                }
            }

            // After --replace the slot mirrors the folder exactly, so record a manifest for later `--sync` runs.
            if replace, sourceRoot != nil, let directory = batch.files.first?.deletingLastPathComponent() {
                try ScreenshotManifest(
                    store: "apple",
                    locale: resolvedLocale,
                    type: batch.type.key,
                    versionId: target.id,
                    versionString: target.versionString,
                    remoteSetId: batch.type.slotKey(versionId: target.id, locale: resolvedLocale),
                    entries: manifestEntries
                ).write(to: directory)
            }
        }

        // 4. Header and search results (always replace the slot's current image).
        var placedCount = 0
        var uploadedImages: [String: AssetLibraryImageInfo] = [:]
        if !resolvedCreative.isEmpty {
            for (slot, languages) in resolvedCreative {
                let image = try await uploadOnce(slot.file, assetLibraryId: assetLibraryId, service: service, cache: &uploadedImages)
                for language in languages {
                    try await CreativeAssetOperations.place(image: image, type: slot.type, language: language, service: service)
                    placedCount += 1
                }
                // A tree folder now mirrors its slot; record it for `--sync`.
                if sourceRoot != nil, let code = slot.locale {
                    try CreativeAssetOperations.writeManifest(
                        directory: slot.file.deletingLastPathComponent(),
                        locale: code,
                        type: slot.type,
                        file: slot.file,
                        imageId: image.id,
                        target: target
                    )
                }
            }
        }

        // 5. Every upload succeeded: only now remove what the folder doesn't have.
        var prunedCount = 0
        if prune {
            for item in leftovers {
                guard let slot = item.slot else { continue }
                Log("🚮 Pruning \(item.placementIds.count) screenshot(s) in [\(item.locale) | \(slot.key)]...".dim)
                for id in item.placementIds {
                    try await service.deletePlacement(id: id)
                    prunedCount += 1
                }
            }
        }

        Log("\n🟢 Asset upload completed!".green.bold)
        Log("  • Version:      ".cyan + "\(target.label) [ID: \(target.id)]")
        if let sourceRoot {
            Log("  • Source Root:  ".cyan + sourceRoot.path)
        }
        if !resolvedBatches.isEmpty {
            Log("  • Sets Updated: ".cyan + "\(resolvedBatches.count)")
            if replace {
                Log("  • Replaced:     ".cyan + "\(totalDeletedCount) existing screenshot(s)")
            }
            Log("  • Uploaded:     ".cyan + "\(uploadedScreenshots.count) screenshot(s)")
            for item in uploadedScreenshots {
                Log("    - [\(item.locale) | \(item.slot.key)] \(item.file.lastPathComponent) [Placement: \(item.id)]".dim)
            }
        }
        if !resolvedCreative.isEmpty {
            Log("  • Header/Search: ".cyan + "\(uploadedImages.count) image(s) uploaded, \(placedCount) placement(s)")
        }
        if prune {
            Log("  • Pruned:       ".cyan + "\(prunedCount) screenshot(s)")
        }
        logKeptLeftovers(leftovers)
        await warnAboutLostPromotionalText(target: target, service: service)
        Log("")
    }

    // MARK: - Languages

    /// Creates missing languages on an app version, with their app info localization first.
    private func createAppLanguages(
        _ missingLocales: [String],
        target: AppleAssetTarget,
        appId: String,
        sourceRoot: URL?,
        service: AppStoreService
    ) async throws -> [Language] {
        var languages: [Language] = []
        let appInfo = try? await service.resolveAppInfo(appId: appId)
        var appInfoLocalizations = (appInfo != nil) ? ((try? await service.fetchAppInfoLocalizations(appInfoId: appInfo!.id)) ?? []) : []
        for missingLocale in missingLocales {
            // Create app info localization first (using `<locale>/metadata/name.txt` if present)
            // so Apple doesn't reject the version localization with a duplicate-name conflict.
            if let appInfo, appInfo.isEditable,
               !appInfoLocalizations.contains(where: { $0.locale.caseInsensitiveCompare(missingLocale) == .orderedSame }) {
                let localName: String? = sourceRoot.flatMap { root in
                    let dir = StoreMetadataFiles.directory(storeRoot: root, locale: missingLocale)
                    let values = try? StoreMetadataFiles.read(directory: dir, fields: [AppleMetadataField.name.field])
                    return CLIValues.trimmedNonEmpty(values?[AppleMetadataField.name.rawValue])
                }
                if let appName = localName ?? AppleLocaleSupport.fallbackAppName(from: appInfoLocalizations) {
                    do {
                        let createdInfo = try await service.createAppInfoLocalization(
                            appInfoId: appInfo.id,
                            locale: missingLocale,
                            name: appName
                        )
                        appInfoLocalizations.append(createdInfo)
                        Log("  ✅ Created app info localization '\(missingLocale)' [ID: \(createdInfo.id)]".green)
                    } catch {
                        Log("  🟡 Could not create app info localization '\(missingLocale)': \(error.localizedDescription)".yellow)
                    }
                }
            }

            Log("🆕 Creating missing App Store localization '\(missingLocale)' on version \(target.label)...".dim)
            let created: Components.Schemas.AppStoreVersionLocalization
            do {
                created = try await service.createVersionLocalization(versionId: target.id, locale: missingLocale)
            } catch let error as AppStoreServiceError {
                throw CommandError(
                    "App Store Connect rejected version localization '\(missingLocale)': \(error.localizedDescription)",
                    hint: AppleLocaleSupport.createHint(for: error)
                )
            }
            languages.append(Language(created))
            Log("  ✅ Created version localization '\(missingLocale)' [ID: \(created.id)]".green)
        }
        return languages
    }

    private func createPageLanguages(_ missingLocales: [String], target: AppleAssetTarget, service: AppStoreService) async throws -> [Language] {
        var languages: [Language] = []
        for locale in missingLocales {
            Log("🆕 Adding language '\(locale)' to version \(target.label)...".dim)
            do {
                languages.append(Language(try await service.createProductPageLocalization(versionId: target.id, locale: locale)))
            } catch let error as AppStoreServiceError {
                throw CommandError(
                    "App Store Connect rejected language '\(locale)' on version \(target.label): \(error.localizedDescription)",
                    hint: AppleProductPageSupport.hint(for: error)
                        ?? "A product page can only have languages the app has. Add it to the app first: 'appitool apple locales create --locale \(locale)'."
                )
            }
            Log("  ✅ Added language '\(locale)'".green)
        }
        return languages
    }

    /// A next page version may start without the texts of the previous one.
    private func warnAboutLostPromotionalText(target: AppleAssetTarget, service: AppStoreService) async {
        guard let versions = target.productPage?.versions, versions.count > 1 else { return }
        await AppleProductPageSupport.warnAboutLostPromotionalText(service: service, previous: versions[1], current: versions[0])
    }

    // MARK: - Slots

    /// Screenshots now in each batch's slot, after checking that no slot would exceed the limit.
    @discardableResult
    private func checkSlotLimits(
        _ batches: [ScreenshotUploadBatch<DisplayType>],
        languages: [Language],
        service: AppStoreService
    ) async throws -> [[AssetLibraryPlacementInfo]] {
        guard !sync else { return [] }  // The sync plan checks its own limits.
        var result: [[AssetLibraryPlacementInfo]] = []
        for batch in batches {
            var existing: [AssetLibraryPlacementInfo] = []
            if let language = languages.first(where: { $0.locale.caseInsensitiveCompare(batch.locale) == .orderedSame }) {
                existing = try await service.fetchPlacements(
                    parent: language.parent,
                    placementTypes: [batch.type.placementType],
                    placementGroup: batch.type.placementGroup
                )
            }
            let total = (replace ? 0 : existing.count) + batch.files.count
            if total > AppleScreenshotSyncTask.maxScreenshotsPerSet {
                throw CommandError(
                    "[\(batch.locale) | \(batch.type.key)] would contain \(total) screenshots (limit \(AppleScreenshotSyncTask.maxScreenshotsPerSet)).",
                    hint: "Use --replace to replace the existing \(existing.count), or --sync to mirror the folder."
                )
            }
            result.append(existing)
        }
        return result
    }

    /// Screenshots on the page whose language or type is not in the folder; `slot` is `nil` for a type appitool doesn't know.
    struct Leftover {
        let locale: String
        let slot: AppleScreenshotSlot?
        let count: Int
        let placementIds: [String]
    }

    private func findLeftovers(
        languages: [Language],
        batches: [ScreenshotUploadBatch<DisplayType>],
        service: AppStoreService
    ) async throws -> [Leftover] {
        var result: [Leftover] = []
        for language in languages {
            let local = Set(batches.filter { $0.locale.caseInsensitiveCompare(language.locale) == .orderedSame }.map(\.type))
            let grouped = try await ScreenshotPlacementOperations.grouped(service: service, parent: language.parent)
            for (slot, placements) in grouped.slots where !local.contains(slot) {
                result.append(Leftover(locale: language.locale, slot: slot, count: placements.count, placementIds: placements.map(\.id)))
            }
            for (_, count) in grouped.unknownGroups.sorted(by: { $0.key < $1.key }) {
                result.append(Leftover(locale: language.locale, slot: nil, count: count, placementIds: []))
            }
        }
        return result
    }

    private func logKeptLeftovers(_ leftovers: [Leftover]) {
        let kept = leftovers.filter { !prune || $0.slot == nil }
        guard !kept.isEmpty else { return }
        Log("🟡 The page keeps screenshots that are not in the folder:".yellow)
        for item in kept {
            Log("    - [\(item.locale) | \(item.slot?.key ?? "a type appitool does not know")] \(item.count) screenshot(s)".yellow)
        }
        if !prune { Log("   Remove them with --prune.".dim) }
    }

    private func logPageDryRun(
        target: AppleAssetTarget,
        screenshots: [ScreenshotUploadBatch<DisplayType>],
        existing: [[AssetLibraryPlacementInfo]],
        creative: [CreativeSlot],
        leftovers: [Leftover]
    ) {
        Log("\n🟡 [Dry Run] Changes to version \(target.label) [State: \(target.state)]:".yellow.bold)
        for (batch, existing) in zip(screenshots, existing) {
            let change = replace && !existing.isEmpty
                ? "replace \(existing.count) with \(batch.files.count)"
                : "add \(batch.files.count)" + (existing.isEmpty ? "" : " to \(existing.count)")
            Log("  • [\(batch.locale) | \(batch.type.key)] \(change) screenshot(s)".bold)
            for file in batch.files { Log("    - \(file.lastPathComponent)".dim) }
        }
        for slot in creative {
            Log("  • [\(slot.locale ?? "all locales") | \(slot.type.rawValue)] place \(slot.file.lastPathComponent)".bold)
        }
        for item in leftovers where prune {
            if let slot = item.slot { Log("  • [\(item.locale) | \(slot.key)] prune \(item.count) screenshot(s)".bold) }
        }
        logKeptLeftovers(leftovers)
        Log("")
    }

    // MARK: - Sync

    private func runSync(
        service: AppStoreService,
        target: AppleAssetTarget,
        assetLibraryId: String,
        screenshots: [(language: Language?, batch: ScreenshotUploadBatch<DisplayType>)],
        creative: [(CreativeSlot, Language?)]
    ) async throws {
        // Plan header/search first (read-only) so a planning error aborts before any screenshot change.
        var creativePlan: [(slot: CreativeSlot, language: Language?, upload: Bool, note: String)] = []
        var errors: [String] = []
        for (slot, language) in creative {
            let code = language?.locale ?? slot.locale ?? "-"
            let label = "[\(code) | \(slot.type.rawValue)]"
            let directory = slot.file.deletingLastPathComponent()
            let placements: [AssetLibraryPlacementInfo]
            if let language {
                placements = try await service.fetchPlacements(parent: language.parent, placementTypes: [slot.type.placementType])
            } else {
                placements = []
            }
            let manifest = try ScreenshotManifest.load(from: directory)
            let sha = try ScreenshotManifest.sha256(of: slot.file)
            guard let manifest else {
                if placements.isEmpty {
                    let note = language == nil ? "new localization (will be created)" : "new slot (no manifest yet)"
                    creativePlan.append((slot, language, true, note))
                } else {
                    errors.append("\(label) has a placed image but the folder has no \(ScreenshotManifest.fileName). Run 'apple assets download' first, or upload without --sync to replace it.")
                }
                continue
            }
            guard manifest.remoteSetId == CreativeAssetOperations.slotKey(locale: code, type: slot.type) else {
                errors.append("\(label) \(ScreenshotManifest.fileName) belongs to slot '\(manifest.remoteSetId)'. Run 'apple assets download' again.")
                continue
            }
            let entry = manifest.entries.first
            let stillPlaced = entry.map { e in placements.contains { $0.imageId == e.remoteId } } ?? false
            if entry?.sha256 == sha && stillPlaced {
                creativePlan.append((slot, language, false, "no changes"))
            } else {
                creativePlan.append((slot, language, true, stillPlaced ? "replace (file changed)" : "place (current image differs)"))
            }
        }
        guard errors.isEmpty else {
            throw CommandError("Asset sync aborted before making changes:\n" + errors.map { "  • \($0)" }.joined(separator: "\n"))
        }

        if !creativePlan.isEmpty {
            Log("\n🔄 Header/search sync plan:".bold)
            for item in creativePlan {
                let code = item.language?.locale ?? item.slot.locale ?? "-"
                Log("  [\(code) | \(item.slot.type.rawValue)] ".cyan + "\(item.slot.file.lastPathComponent): \(item.note)".dim)
            }
        }

        var summary = AppleScreenshotSyncTask.Summary()
        if !screenshots.isEmpty {
            summary = try await AppleScreenshotSyncTask(
                service: service,
                target: target,
                assetLibraryId: assetLibraryId,
                targets: screenshots.map { .init(language: $0.language, batch: $0.batch) },
                waitProcessing: waitProcessing,
                dryRun: dryRun
            ).run()
        } else if dryRun {
            Log("\n🟡 [Dry Run] No changes were made.".yellow.bold + "\n")
        }
        if dryRun { return }

        var placed = 0
        let pending = creativePlan.filter(\.upload)
        if !pending.isEmpty {
            var cache: [String: AssetLibraryImageInfo] = [:]
            for item in pending {
                guard let language = item.language else {
                    throw CommandError("Localization '\(item.slot.locale ?? "-")' was not created before placing \(item.slot.type.rawValue).")
                }
                let image = try await uploadOnce(item.slot.file, assetLibraryId: assetLibraryId, service: service, cache: &cache)
                try await CreativeAssetOperations.place(image: image, type: item.slot.type, language: language, service: service)
                placed += 1
                try CreativeAssetOperations.writeManifest(
                    directory: item.slot.file.deletingLastPathComponent(),
                    locale: language.locale,
                    type: item.slot.type,
                    file: item.slot.file,
                    imageId: image.id,
                    target: target
                )
            }
        }

        Log("\n🟢 Asset sync completed!".green.bold)
        Log("  • Version:        ".cyan + "\(target.label) [ID: \(target.id)]")
        if !screenshots.isEmpty {
            Log("  • Sets Changed:   ".cyan + "\(summary.setsChanged) of \(screenshots.count)")
            Log("  • Uploaded:       ".cyan + "\(summary.uploaded)")
            Log("  • Deleted:        ".cyan + "\(summary.deleted)")
            Log("  • Reordered:      ".cyan + "\(summary.reordered) set(s)")
        }
        if !creativePlan.isEmpty {
            Log("  • Header/Search:  ".cyan + "\(placed) of \(creativePlan.count) slot(s) updated")
        }
        Log("")
    }

    // MARK: - Helpers

    private func uploadOnce(
        _ file: URL,
        assetLibraryId: String,
        service: AppStoreService,
        cache: inout [String: AssetLibraryImageInfo]
    ) async throws -> AssetLibraryImageInfo {
        if let cached = cache[file.path] { return cached }
        Log("📤 Uploading \(file.lastPathComponent) to the Asset Library...".dim)
        let image = try await service.uploadAssetLibraryImage(assetLibraryId: assetLibraryId, fileUrl: file, waitForProcessing: waitProcessing)
        cache[file.path] = image
        Log("  ✅ Image \(image.id) [State: \(image.state)]".green)
        return image
    }

    private func logDryRun(
        candidate: (appId: String?, bundleId: String?),
        platform: Components.Schemas.Platform,
        sourceRoot: URL?,
        screenshots: [ScreenshotUploadBatch<DisplayType>],
        creative: [CreativeSlot]
    ) {
        let totalFiles = screenshots.reduce(0) { $0 + $1.files.count }
        Log("\n🟡 [Dry Run] App Store Connect Asset Upload Preview".yellow.bold)
        Log("  • Target App:   ".cyan + (candidate.appId ?? candidate.bundleId ?? "(auto-detect)"))
        Log("  • Platform:     ".cyan + platform.rawValue)
        if let v = CLIValues.trimmedNonEmpty(app.appVersion) {
            Log("  • Version:      ".cyan + v)
        }
        if let sourceRoot {
            Log("  • Source Root:  ".cyan + sourceRoot.path)
        }
        Log("  • Replace:      ".cyan + "\(replace)")
        Log("  • Wait Process: ".cyan + "\(waitProcessing)")
        Log("  • Plan:         ".cyan + "\(totalFiles) screenshot(s) across \(screenshots.count) set(s), \(creative.count) header/search slot(s)")
        for batch in screenshots {
            Log("  • [\(batch.locale) | \(batch.type.key)] (\(batch.files.count) file(s))".bold)
            for file in batch.files {
                Log("    - \(file.lastPathComponent) (\(file.path))".dim)
            }
        }
        for slot in creative {
            Log("  • [\(slot.locale ?? "all locales") | \(slot.type.rawValue)] \(slot.file.lastPathComponent)".bold)
        }
        Log("")
    }
}
