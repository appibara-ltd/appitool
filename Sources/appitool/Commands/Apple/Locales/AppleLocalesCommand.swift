import ArgumentParser
import Foundation
import AppStoreConnectAPI
import AppleServices
import Rainbow

/// Manages App Store Connect localizations (languages) on the target version and app info.
struct AppleLocalesCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "locales",
        abstract: "List, add, and remove App Store Connect localizations.",
        subcommands: [
            AppleLocalesListCommand.self,
            AppleLocalesCreateCommand.self,
            AppleLocalesDeleteCommand.self,
        ]
    )
}

// MARK: - List

struct AppleLocalesListCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "Lists App Store Connect localizations on the resolved version and app info."
    )

    @OptionGroup
    var app: AppleAssetAppOptions

    func execute() async throws {
        Log("🔍 Resolving App Store version and app info...".dim)
        let context = try await AppleMetadataContext.resolve(app: app)
        let locales = context.remoteLocales
        if locales.isEmpty {
            Log("🟡 No localizations found on version \(context.versionLabel).".yellow)
            return
        }

        Log("\n🌐 App Store localizations (\(locales.count)) for version \(context.versionLabel):".bold)
        for code in locales {
            let versionLoc = context.versionLocalization(code)
            let infoLoc = context.appInfoLocalization(code)
            var parts: [String] = []
            if let versionLoc {
                parts.append("version: \(versionLoc.id)")
            } else {
                parts.append("version: missing")
            }
            if let infoLoc {
                let nameSuffix = infoLoc.name.map { " \"\($0)\"" } ?? ""
                parts.append("app info: \(infoLoc.id)\(nameSuffix)")
            } else {
                parts.append("app info: missing")
            }
            Log("  • \(code)".cyan.bold + " (\(parts.joined(separator: " · ")))".dim)
        }
        Log("")
    }
}

// MARK: - Create

struct AppleLocalesCreateCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "create",
        abstract: "Adds a new localization to the editable App Store version and app info."
    )

    @OptionGroup
    var app: AppleAssetAppOptions

    @Option(name: .long, help: "App Store locale code to add (e.g. tr, de-DE, fr-FR).")
    var locale: String

    @Option(name: .shortAndLong, help: "Localized app name for the app info localization (defaults to an existing localization's app name).")
    var name: String?

    @Flag(name: .long, help: "Preview which localizations would be created without modifying App Store Connect.")
    var dryRun: Bool = false

    func validate() throws {
        guard CLIValues.trimmedNonEmpty(locale) != nil else {
            throw ValidationError("--locale cannot be empty.")
        }
    }

    func execute() async throws {
        let targetLocale = locale.trimmingCharacters(in: .whitespacesAndNewlines)
        Log("🔍 Resolving App Store version and app info...".dim)
        let context = try await AppleMetadataContext.resolve(app: app)

        let existingVersion = context.versionLocalization(targetLocale)
        let existingInfo = context.appInfoLocalization(targetLocale)
        if existingVersion != nil && existingInfo != nil {
            Log("🟢 Locale '\(existingVersion?.attributes?.locale ?? targetLocale)' already exists on version \(context.versionLabel) and app info.".green)
            return
        }

        let needsVersion = existingVersion == nil
        let needsInfo = existingInfo == nil

        if needsVersion && !context.isVersionEditable {
            throw CommandError(
                "Version \(context.versionLabel) [\(context.versionState)] is not editable; cannot add locale '\(targetLocale)'.",
                hint: "Create a new version ('appitool apple versions create') or pass --app-version."
            )
        }

        let resolvedName: String?
        if needsInfo && context.appInfo.isEditable {
            let candidateName = CLIValues.trimmedNonEmpty(name) ?? AppleLocaleSupport.fallbackAppName(from: context.appInfoLocalizations)
            guard let candidateName else {
                throw CommandError(
                    "Missing app name for new app info localization '\(targetLocale)'.",
                    hint: "Pass -n, --name <app-name>."
                )
            }
            resolvedName = candidateName
        } else {
            resolvedName = nil
        }

        if dryRun {
            var actions: [String] = []
            if needsInfo && context.appInfo.isEditable {
                actions.append("app info localization (name: \"\(resolvedName ?? "")\")")
            } else if needsInfo {
                Log("🟡 App info is \(context.appInfo.state ?? "UNKNOWN") (not editable); would skip app info localization.".yellow)
            }
            if needsVersion { actions.append("version localization on \(context.versionLabel)") }
            Log("🟡 [Dry Run] Would create \(actions.joined(separator: " and ")) for locale '\(targetLocale)'.".yellow)
            return
        }

        // Create app info localization first so Apple uses the requested `-n, --name` rather than
        // copying the primary locale's name when the version localization is created.
        var createdParts: [String] = []
        if needsInfo {
            if context.appInfo.isEditable, let appName = resolvedName {
                Log("🆕 Creating app info localization '\(targetLocale)' (name: \"\(appName)\")...".dim)
                do {
                    let created = try await context.service.createAppInfoLocalization(
                        appInfoId: context.appInfo.id,
                        locale: targetLocale,
                        name: appName
                    )
                    createdParts.append("app info [ID: \(created.id)]")
                } catch let error as AppStoreServiceError {
                    throw CommandError(
                        "App Store Connect rejected app info localization '\(targetLocale)': \(error.localizedDescription)",
                        hint: AppleLocaleSupport.createHint(for: error)
                    )
                }
            } else {
                Log("🟡 App info is \(context.appInfo.state ?? "UNKNOWN") (not editable); skipped app info localization for '\(targetLocale)'.".yellow)
            }
        }

        if needsVersion {
            Log("🆕 Creating version localization '\(targetLocale)' on version \(context.versionLabel)...".dim)
            do {
                let created = try await context.service.createVersionLocalization(versionId: context.version.id, locale: targetLocale)
                createdParts.append("version [ID: \(created.id)]")
            } catch let error as AppStoreServiceError {
                throw CommandError(
                    "App Store Connect rejected version localization '\(targetLocale)': \(error.localizedDescription)",
                    hint: AppleLocaleSupport.createHint(for: error)
                )
            }
        }

        Log("🟢 Added locale '\(targetLocale)' (\(createdParts.joined(separator: ", "))).".green.bold)
    }
}

// MARK: - Delete

struct AppleLocalesDeleteCommand: DestructiveCommand {
    static let configuration = CommandConfiguration(
        commandName: "delete",
        abstract: "Removes a localization from the editable App Store version and app info."
    )

    var destructiveCommandDescription: String { "apple locales delete" }

    @OptionGroup
    var app: AppleAssetAppOptions

    @OptionGroup
    var ciOptions: GlobalCIOptions

    @Option(name: .long, help: "App Store locale code to remove (e.g. tr, de-DE).")
    var locale: String

    @Flag(name: .long, help: "Show which localizations would be deleted without deleting them.")
    var dryRun: Bool = false

    func validate() throws {
        guard CLIValues.trimmedNonEmpty(locale) != nil else {
            throw ValidationError("--locale cannot be empty.")
        }
    }

    func execute() async throws {
        let targetLocale = locale.trimmingCharacters(in: .whitespacesAndNewlines)
        Log("🔍 Resolving App Store version and app info...".dim)
        let context = try await AppleMetadataContext.resolve(app: app)

        let versionLoc = context.versionLocalization(targetLocale)
        let infoLoc = context.appInfoLocalization(targetLocale)
        guard versionLoc != nil || infoLoc != nil else {
            Log("🟡 Locale '\(targetLocale)' was not found on version \(context.versionLabel) or app info.".yellow)
            return
        }

        if versionLoc != nil && !context.isVersionEditable {
            throw CommandError(
                "Version \(context.versionLabel) [\(context.versionState)] is not editable; cannot remove locale '\(targetLocale)'.",
                hint: "Create a new version ('appitool apple versions create') or pass --app-version."
            )
        }

        let canonicalLocale = versionLoc?.attributes?.locale ?? infoLoc?.locale ?? targetLocale

        if dryRun {
            var targets: [String] = []
            if let versionLoc { targets.append("version localization [ID: \(versionLoc.id)]") }
            if let infoLoc, context.appInfo.isEditable {
                targets.append("app info localization [ID: \(infoLoc.id)]")
            } else if infoLoc != nil {
                Log("🟡 App info is \(context.appInfo.state ?? "UNKNOWN") (not editable); would skip deleting app info localization.".yellow)
            }
            Log("🟡 [Dry Run] Would delete \(targets.joined(separator: " and ")) for locale '\(canonicalLocale)'.".yellow)
            return
        }

        var deletedParts: [String] = []
        if let versionLoc {
            Log("🚮 Deleting version localization '\(canonicalLocale)' [ID: \(versionLoc.id)]...".dim)
            do {
                if try await context.service.deleteVersionLocalization(id: versionLoc.id) {
                    deletedParts.append("version")
                }
            } catch let error as AppStoreServiceError {
                throw CommandError(
                    "App Store Connect refused to delete version localization '\(canonicalLocale)': \(error.localizedDescription)",
                    hint: AppleLocaleSupport.deleteHint(for: error)
                )
            }
        }

        if let infoLoc {
            if context.appInfo.isEditable {
                Log("🚮 Deleting app info localization '\(canonicalLocale)' [ID: \(infoLoc.id)]...".dim)
                do {
                    if try await context.service.deleteAppInfoLocalization(id: infoLoc.id) {
                        deletedParts.append("app info")
                    }
                } catch let error as AppStoreServiceError {
                    throw CommandError(
                        "App Store Connect refused to delete app info localization '\(canonicalLocale)': \(error.localizedDescription)",
                        hint: AppleLocaleSupport.deleteHint(for: error)
                    )
                }
            } else {
                Log("🟡 App info is \(context.appInfo.state ?? "UNKNOWN") (not editable); skipped deleting app info localization for '\(canonicalLocale)'.".yellow)
            }
        }

        if deletedParts.isEmpty {
            Log("🟡 Locale '\(canonicalLocale)' was already removed.".yellow)
        } else {
            Log("🟢 Deleted locale '\(canonicalLocale)' (\(deletedParts.joined(separator: ", "))).".green.bold)
        }
    }
}

// MARK: - Shared Helpers

enum AppleLocaleSupport {
    /// Picks a fallback app name from existing app info localizations (`en-US` preferred, otherwise first non-empty name).
    static func fallbackAppName(from localizations: [AppInfoLocalizationValues]) -> String? {
        if let enUS = localizations.first(where: { $0.locale.caseInsensitiveCompare("en-US") == .orderedSame }),
           let name = CLIValues.trimmedNonEmpty(enUS.name) {
            return name
        }
        return localizations.lazy.compactMap { CLIValues.trimmedNonEmpty($0.name) }.first
    }

    static func createHint(for error: AppStoreServiceError) -> String? {
        guard case .apiError(let status, _) = error else { return nil }
        switch status {
        case 400, 422:
            return "Verify the locale code is supported by App Store Connect (e.g. en-US, tr, de-DE, fr-FR, zh-Hans)."
        case 409:
            return "The localization may already exist, the version/app info may not be editable, or the app name may already be taken in this locale (pass -n, --name with a unique name)."
        case 401, 403:
            return "The API key may lack permission to edit localizations (App Manager or Admin role required)."
        default:
            return nil
        }
    }

    static func deleteHint(for error: AppStoreServiceError) -> String? {
        guard case .apiError(let status, _) = error else { return nil }
        switch status {
        case 409, 422:
            return "The app's primary locale cannot be deleted, and only editable versions/app infos allow removing localizations."
        case 401, 403:
            return "The API key may lack permission to delete localizations (App Manager or Admin role required)."
        default:
            return nil
        }
    }
}
