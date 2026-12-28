import Foundation

/// `listing.csv` of a product page: one row per language, one column per text. `export` makes it from the
/// `<locale>/metadata/` text files, and `import` brings changed cells back into them.
struct ProductPageTexts: Sendable, Equatable {
    static let fileName = "listing.csv"
    static let languageColumn = "language"
    /// Cells Excel and Numbers make when a text looks like a formula, e.g. because it starts with '-'.
    private static let formulaErrors: Set<String> = ["#NAME?", "#VALUE!", "#REF!", "#ERROR!", "#N/A", "#DIV/0!", "#NULL!", "#NUM!"]

    struct Row: Sendable, Equatable {
        let locale: String
        /// Filled cells by field key.
        let values: [String: String]
    }

    let fields: [StoreMetadataField]
    let rows: [Row]

    /// UTF-8 with a byte order mark, so Excel reads letters such as ş and é correctly.
    var data: Data {
        let lines = [CSV.line([Self.languageColumn] + fields.map(\.key))]
            + rows.map { row in CSV.line([row.locale] + fields.map { row.values[$0.key] ?? "" }) }
        return Data([0xEF, 0xBB, 0xBF]) + Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    init(fields: [StoreMetadataField], rows: [Row]) {
        self.fields = fields
        self.rows = rows
    }

    /// Reads and checks a whole file; every problem is named with its row and column.
    init(contentsOf url: URL, fields: [StoreMetadataField]) throws {
        let table: [[String]]
        do {
            table = try CSV.rows(Data(contentsOf: url))
        } catch let error as CSV.ParseError {
            throw CommandError(
                "Can't read \(url.path): \(error.message)",
                hint: "Save it as CSV with the encoding UTF-8 ('CSV UTF-8' in Excel, 'Unicode (UTF-8)' in Numbers)."
            )
        } catch {
            throw CommandError("Can't read \(url.path): \(error.localizedDescription)")
        }

        let expected = [Self.languageColumn] + fields.map(\.key)
        let header = (table.first ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        guard header.contains(Self.languageColumn) else {
            throw CommandError(
                "\(url.path) has no '\(Self.languageColumn)' column in its first row.",
                hint: "The columns are: \(expected.joined(separator: ", ")). Each needs its own column in the spreadsheet."
            )
        }

        var problems: [String] = []
        for (index, column) in header.enumerated() where !column.isEmpty {
            if !expected.contains(column) {
                problems.append("Row 1: unknown column '\(column)' (use \(expected.joined(separator: ", "))).")
            } else if header.firstIndex(of: column) != index {
                problems.append("Row 1: the column '\(column)' is there more than once.")
            }
        }

        var rows: [Row] = []
        var rowOfLanguage: [String: Int] = [:]
        for (index, cells) in table.enumerated().dropFirst() {
            let number = index + 1
            let texts = cells.map { StoreMetadataFiles.normalize($0).replacingOccurrences(of: "\r", with: "\n") }
            guard texts.contains(where: { !$0.isEmpty }) else { continue }

            var values: [String: String] = [:]
            var locale = ""
            for (column, text) in texts.enumerated() where !text.isEmpty {
                guard column < header.count, !header[column].isEmpty else {
                    problems.append("Row \(number): a text is in a column without a name.")
                    continue
                }
                let name = header[column]
                if name == Self.languageColumn {
                    locale = text
                } else if Self.formulaErrors.contains(text) {
                    problems.append("Row \(number), \(name): '\(text)' is a formula error, not a text. The spreadsheet app took the text for a formula; format the cell as text and enter it again.")
                } else if let field = fields.first(where: { $0.key == name }) {
                    if let limit = field.maxLength, text.count > limit {
                        problems.append("Row \(number), \(name): the text has \(text.count) characters (limit \(limit)).")
                    }
                    values[name] = text
                }
            }

            if locale.isEmpty {
                problems.append("Row \(number): the language is missing.")
            } else if !GoogleMetadataUploadCommand.isLanguageTag(locale) {
                problems.append("Row \(number): '\(locale)' is not a language code (e.g. en-US, tr-TR).")
            } else if let first = rowOfLanguage[locale.lowercased()] {
                problems.append("Row \(number): the language '\(locale)' is already in row \(first).")
            } else {
                rowOfLanguage[locale.lowercased()] = number
                rows.append(Row(locale: locale, values: values))
            }
        }
        guard problems.isEmpty else {
            throw CommandError("\(url.path) can't be used; nothing was changed:\n" + problems.map { "  • \($0)" }.joined(separator: "\n"))
        }
        self.init(fields: fields, rows: rows)
    }

    /// Filled cells that differ from the text files of the page. The language keeps the spelling of its folder.
    func changes(in pageFolder: URL, localeFilter: String? = nil) throws -> [StoreMetadataChange] {
        let folders = try Self.languageFolders(of: pageFolder)
        return try rows.flatMap { row -> [StoreMetadataChange] in
            if let localeFilter, row.locale.caseInsensitiveCompare(localeFilter) != .orderedSame { return [] }
            let locale = folders.first { $0.caseInsensitiveCompare(row.locale) == .orderedSame } ?? row.locale
            let current = try StoreMetadataFiles.read(
                directory: StoreMetadataFiles.directory(storeRoot: pageFolder, locale: locale), fields: fields
            )
            return StoreMetadataFiles.diff(locale: locale, fields: fields, local: row.values, remote: current.mapValues(Optional.some))
        }
    }

    /// Language folders of a page, sorted; `metadata/` and other folders are left out.
    static func languageFolders(of pageFolder: URL) throws -> [String] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: pageFolder.path) else { return [] }
        return try fm.contentsOfDirectory(at: pageFolder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            .map(\.lastPathComponent)
            .filter { $0 != StoreMetadataFiles.folderName && GoogleMetadataUploadCommand.isLanguageTag($0) }
            .sorted()
    }

    /// Shared body of `google product-pages import` and `apple product-pages import`.
    static func importFile(
        _ path: String, fields: [StoreMetadataField], pageFolder: URL, locale: String?, dryRun: Bool, nextStep: String
    ) throws {
        let url = ScreenshotFileResolver.expandPath(path)
        let texts = try ProductPageTexts(contentsOf: url, fields: fields)
        let localeFilter = CLIValues.trimmedNonEmpty(locale)
        if let localeFilter, !texts.rows.contains(where: { $0.locale.caseInsensitiveCompare(localeFilter) == .orderedSame }) {
            throw CommandError("\(url.path) has no row for the language '\(localeFilter)'; nothing was changed.")
        }
        let changes = try texts.changes(in: pageFolder, localeFilter: localeFilter)
        guard !changes.isEmpty else {
            Log("🟢 The text files already have every text of \(url.lastPathComponent); nothing was changed.".green)
            return
        }
        for change in changes { Log("  [\(change.locale)] ".cyan + StoreMetadataFiles.describe(change)) }
        let languages = Set(changes.map(\.locale)).count
        if dryRun {
            Log("🟡 [Dry Run] Would change \(changes.count) text(s) in \(languages) language(s) in \(pageFolder.path)".yellow)
            return
        }
        for change in changes {
            try StoreMetadataFiles.write(
                directory: StoreMetadataFiles.directory(storeRoot: pageFolder, locale: change.locale), values: [(change.field, change.local)]
            )
        }
        Log("🟢 Imported \(changes.count) text(s) in \(languages) language(s) into \(pageFolder.path)".green.bold)
        Log("💡 \(nextStep)")
    }
}
