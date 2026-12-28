import ArgumentParser
import Foundation
import Rainbow

/// Google's API has no custom store listings, so these commands prepare them in local folders with the same names as
/// `apple product-pages`; the pages are then entered in Play Console.
struct GoogleProductPagesCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "product-pages",
        abstract: "List, check, create, update, delete, export, and import local product pages (custom store listings).",
        discussion: "Google's API has no custom store listings. These commands work on local folders only and never change Play Console.",
        subcommands: [
            GoogleProductPagesListCommand.self,
            GoogleProductPagesCheckCommand.self,
            GoogleProductPagesCreateCommand.self,
            GoogleProductPagesUpdateCommand.self,
            GoogleProductPagesDeleteCommand.self,
            GoogleProductPagesExportCommand.self,
            GoogleProductPagesImportCommand.self,
        ]
    )
}

extension GoogleProductPageStatus: ExpressibleByArgument {}

/// The app whose local product pages a command works on.
struct GoogleProductPageAppOptions: ParsableArguments, Sendable {
    @Option(name: .long, help: "Target Android package name (defaults to GOOGLE_PACKAGE_NAME in .env or local Android project).")
    var packageName: String?

    func resolve() throws -> GoogleProductPageStore {
        GoogleProductPageStore(packageName: try GooglePlayAppOptions.requirePackageName(explicit: packageName))
    }
}

/// All local product pages of one app.
struct GoogleProductPageStore: Sendable {
    let packageName: String
    let root: URL
    let defaultStoreRoot: URL

    init(packageName: String) {
        self.packageName = packageName
        root = AppitoolPaths.googleProductPagesDirectory(project: packageName)
        defaultStoreRoot = GoogleMetadataSupport.defaultStoreRoot(packageName: packageName)
    }

    func folder(_ id: String) -> URL { root.appendingPathComponent(id) }

    func page(id: String) throws -> GoogleProductPage? {
        guard GoogleProductPageID.problem(id) == nil else { return nil }
        return try GoogleProductPage.load(id: id, root: root, defaultStoreRoot: defaultStoreRoot)
    }

    func pages() throws -> [GoogleProductPage] {
        try GoogleProductPage.scan(root: root).ids.compactMap {
            try GoogleProductPage.load(id: $0, root: root, defaultStoreRoot: defaultStoreRoot)
        }
    }

    /// The page with exactly this name, or `nil`. Several pages with the same name are an error.
    func page(named name: String) throws -> GoogleProductPage? {
        let matches = try pages().filter { $0.name == name }
        guard matches.count < 2 else {
            throw CommandError(
                "\(matches.count) product pages are named '\(name)': \(matches.map(\.id).joined(separator: ", ")).",
                hint: "Use --product-page with one of these IDs."
            )
        }
        return matches.first
    }

    /// The page with this ID; none is an error.
    func requirePage(id: String) throws -> GoogleProductPage {
        if let page = try page(id: id) { return page }
        throw try unknown("ID", id)
    }

    /// The page with this ID or exact name; none is an error.
    func requirePage(idOrName value: String) throws -> GoogleProductPage {
        if let page = try page(id: value) ?? page(named: value) { return page }
        throw try unknown("ID or name", value)
    }

    private func unknown(_ kind: String, _ value: String) throws -> CommandError {
        let ids = try GoogleProductPage.scan(root: root).ids.joined(separator: ", ")
        return CommandError("There is no local product page with the \(kind) '\(value)' (available: \(ids.isEmpty ? "none" : ids)).")
    }
}

enum GoogleProductPageSupport {
    static let localOnlyNote = "This is the local copy only; Play Console was not read or changed."

    static func label(_ page: GoogleProductPage) -> String { "'\(page.name)' [ID: \(page.id)]" }

    static func badge(_ status: GoogleProductPageStatus) -> String {
        switch status {
        case .ready: return status.rawValue.green
        case .exported: return status.rawValue.cyan
        case .invalid: return status.rawValue.yellow
        case .missing: return status.rawValue.red
        }
    }

    static func logDetails(_ page: GoogleProductPage, packageName: String) {
        let languages = page.locales.map { $0 == page.file.defaultLanguage ? "\($0) (default)" : $0 }
        Log("   Link:      ".dim + GoogleProductPage.link(packageName: packageName, id: page.id))
        Log("   Languages: ".dim + (languages.isEmpty ? "none" : languages.joined(separator: ", ")))
        Log("   Images:    ".dim + "\(page.imageCount)")
        Log("   Folder:    ".dim + page.folder.path)
    }

    static func logProblems(_ page: GoogleProductPage) {
        for problem in page.problems { Log("   🔴 \(problem)".red) }
        for warning in page.warnings { Log("   🟡 \(warning)".yellow) }
    }

    static func countWarning(_ count: Int) -> String? {
        guard count > GoogleProductPage.maximumCount else { return nil }
        return "There are \(count) local pages; Google allows \(GoogleProductPage.maximumCount) custom store listings per app."
    }
}

/// Fixed `--json` format of `list`, `check` and `create`, like `apple product-pages`. Empty values are written as
/// `null`, never left out.
struct GoogleProductPageJSON: Encodable {
    struct Page: Encodable {
        let id: String
        let name: String
        let url: String
        let defaultLanguage: String
        let languages: [String]
        let images: Int
        let folder: String
        let problems: [String]
        let warnings: [String]
    }

    let page: GoogleProductPage?
    let packageName: String

    enum CodingKeys: String, CodingKey { case status, page }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode((page?.status ?? .missing).rawValue, forKey: .status)
        try container.encode(page.map {
            Page(
                id: $0.id, name: $0.name, url: GoogleProductPage.link(packageName: packageName, id: $0.id),
                defaultLanguage: $0.file.defaultLanguage, languages: $0.locales, images: $0.imageCount,
                folder: $0.folder.path, problems: $0.problems, warnings: $0.warnings
            )
        }, forKey: .page)
    }
}
