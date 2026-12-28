import Foundation
import GoogleServices

/// What a local Google Play product page (custom store listing) can be used for. There is no "live": Google's API has
/// no custom store listings, so appitool can't know.
enum GoogleProductPageStatus: String, CaseIterable, Sendable {
    /// There is no local page with this name or ID.
    case missing
    /// The page has problems that Play Console would refuse.
    case invalid
    /// Complete, and changed since the last export or never exported.
    case ready
    /// Complete, and the same as at the last export.
    case exported
}

/// `page.json` of a page folder: what the folders and files can't say.
struct GoogleProductPageFile: Codable, Sendable, Equatable {
    struct Export: Codable, Sendable, Equatable {
        let date: Date
        /// The name and default language are part of the export too.
        let name: String
        let defaultLanguage: String
        /// SHA-256 of every exported file by its path in the page folder.
        let files: [String: String]
    }

    static let fileName = "page.json"

    var name: String
    var defaultLanguage: String
    var lastExport: Export?

    static func load(from folder: URL) throws -> GoogleProductPageFile? {
        let url = folder.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(Self.self, from: Data(contentsOf: url))
        } catch {
            throw CommandError(
                "Can't read \(url.path): \(error.localizedDescription)",
                hint: "Correct the file, or remove it and run 'appitool google product-pages create --id \(folder.lastPathComponent)' again."
            )
        }
    }

    func write(to folder: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        var data = try encoder.encode(self)
        data.append(0x0A)
        try data.write(to: folder.appendingPathComponent(Self.fileName), options: .atomic)
    }
}

/// The ID of a page: the `listing=` part of its store link and the name of its folder.
enum GoogleProductPageID {
    /// Google uses this one for its own dialogs.
    static let reserved = "playintegrity"

    /// Why Play Console, or the folder, can't use this ID; `nil` when it can.
    static func problem(_ id: String) -> String? {
        if id.isEmpty { return "The ID can't be empty." }
        if id.wholeMatch(of: /[a-z0-9._~-]+/) == nil {
            return "The ID '\(id)' has characters a store link can't have. Use only a-z, 0-9, '.', '-', '_' and '~'."
        }
        // Dots at the start hide the folder, and '..' would leave it.
        if id.hasPrefix(".") || id.contains("..") { return "The ID '\(id)' can't start with a dot or contain '..'." }
        if id == reserved { return "The ID '\(id)' is reserved by Google." }
        return nil
    }

    /// `Winter Sale` → `winter-sale`. Empty when the name has no letter a link can have.
    static func make(from name: String) -> String {
        let plain = name.lowercased()
            .replacingOccurrences(of: "ı", with: "i")
            .replacingOccurrences(of: "ß", with: "ss")
            .folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US"))
        return plain
            .split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
            .joined(separator: "-")
    }
}

/// A page folder: `<store root>/google-product-pages/<id>/` with `<locale>/<type>/` and `<locale>/metadata/`.
struct GoogleProductPage: Sendable {
    struct Slot: Sendable {
        let locale: String
        let type: GooglePlayImageType
        /// In store order.
        let files: [URL]
    }

    /// The texts a page has of its own, in the order Play Console shows them.
    static let textFields: [GoogleMetadataField] = [.title, .shortDescription, .fullDescription]
    /// Google allows this many custom store listings per app.
    static let maximumCount = 50

    let id: String
    let folder: URL
    let file: GoogleProductPageFile
    let locales: [String]
    /// Texts by language, then by field key; missing and empty ones are left out.
    let texts: [String: [String: String]]
    let slots: [Slot]
    /// What Play Console would refuse.
    let problems: [String]
    /// What may be intended.
    let warnings: [String]
    let status: GoogleProductPageStatus

    var name: String { file.name }
    var imageCount: Int { slots.reduce(0) { $0 + $1.files.count } }

    static func link(packageName: String, id: String) -> String {
        "https://play.google.com/store/apps/details?id=\(packageName)&listing=\(id)"
    }
}

// MARK: - Reading

extension GoogleProductPage {
    /// Folders in `root` that hold a page, sorted by ID; `unregistered` are those without a `page.json`.
    static func scan(root: URL) throws -> (ids: [String], unregistered: [String]) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return ([], []) }
        var ids: [String] = []
        var unregistered: [String] = []
        for folder in try subfolders(of: root) {
            let hasFile = fm.fileExists(atPath: folder.appendingPathComponent(GoogleProductPageFile.fileName).path)
            if hasFile { ids.append(folder.lastPathComponent) } else { unregistered.append(folder.lastPathComponent) }
        }
        return (ids, unregistered)
    }

    /// Reads and checks one page; `nil` when the folder has no `page.json`.
    /// - Parameter defaultStoreRoot: the locally stored default listing, to find languages this page lacks.
    static func load(id: String, root: URL, defaultStoreRoot: URL) throws -> GoogleProductPage? {
        let folder = root.appendingPathComponent(id)
        guard let file = try GoogleProductPageFile.load(from: folder) else { return nil }

        var problems: [String] = []
        var warnings: [String] = []
        if let problem = GoogleProductPageID.problem(id) { problems.append(problem) }

        var locales: [String] = []
        var texts: [String: [String: String]] = [:]
        var slots: [Slot] = []
        for localeFolder in try subfolders(of: folder) {
            let locale = localeFolder.lastPathComponent
            guard GoogleMetadataUploadCommand.isLanguageTag(locale) else {
                problems.append("The folder '\(locale)' is not a language code (e.g. en-US, tr-TR).")
                continue
            }
            locales.append(locale)
            let fields = textFields.map(\.field)
            let values = try StoreMetadataFiles.read(
                directory: StoreMetadataFiles.directory(storeRoot: folder, locale: locale), fields: fields
            )
            texts[locale] = values
            for field in fields where values[field.key] == nil {
                problems.append("[\(locale)] \(field.displayName) is missing: metadata/\(field.key).txt")
            }
            problems += StoreMetadataFiles.lengthErrors(locale: locale, fields: fields, local: values)

            for typeFolder in try subfolders(of: localeFolder) where typeFolder.lastPathComponent != StoreMetadataFiles.folderName {
                let checked = try readSlot(typeFolder, locale: locale)
                problems += checked.problems
                warnings += checked.warnings
                guard let slot = checked.slot else { continue }
                if slots.contains(where: { $0.locale == locale && $0.type == slot.type }) {
                    problems.append("[\(locale)] More than one folder holds \(slot.type.cliKey) images. Keep only '\(slot.type.cliKey)/'.")
                }
                slots.append(slot)
            }
        }

        if let defaultLocale = locales.first(where: { $0.caseInsensitiveCompare(file.defaultLanguage) == .orderedSame }) {
            // Other languages show the images of the default language, so only that one needs all of them.
            for type in GooglePlayImageType.allCases {
                guard case .required = type.spec.requirement else { continue }
                if !slots.contains(where: { $0.locale == defaultLocale && $0.type == type }) {
                    problems.append("[\(defaultLocale)] \(type.spec.displayName) missing: \(type.cliKey)/")
                }
            }
        } else {
            problems.append("The default language '\(file.defaultLanguage)' has no folder.")
        }

        let known = Set(locales.map { $0.lowercased() })
        let lacking = StoreMetadataFiles.locales(storeRoot: defaultStoreRoot).filter { !known.contains($0.lowercased()) }
        if !lacking.isEmpty {
            warnings.append("The default listing also has \(lacking.joined(separator: ", ")). Google doesn't translate custom listings: these users see '\(file.defaultLanguage)'.")
        }

        let status: GoogleProductPageStatus
        if !problems.isEmpty {
            status = .invalid
        } else if let export = file.lastExport, export.name == file.name, export.defaultLanguage == file.defaultLanguage,
                  export.files == (try fingerprints(folder: folder, texts: texts, slots: slots)) {
            status = .exported
        } else {
            status = .ready
        }
        return GoogleProductPage(
            id: id, folder: folder, file: file, locales: locales, texts: texts, slots: slots,
            problems: problems, warnings: warnings, status: status
        )
    }

    /// SHA-256 of every text and image by its path in the page folder.
    static func fingerprints(folder: URL, texts: [String: [String: String]], slots: [Slot]) throws -> [String: String] {
        var result: [String: String] = [:]
        for (locale, values) in texts {
            let directory = StoreMetadataFiles.directory(storeRoot: folder, locale: locale)
            for key in values.keys {
                result["\(locale)/\(StoreMetadataFiles.folderName)/\(key).txt"] =
                    try ScreenshotManifest.sha256(of: directory.appendingPathComponent("\(key).txt"))
            }
        }
        for slot in slots {
            for file in slot.files {
                let type = file.deletingLastPathComponent().lastPathComponent
                result["\(slot.locale)/\(type)/\(file.lastPathComponent)"] = try ScreenshotManifest.sha256(of: file)
            }
        }
        return result
    }

    private static func readSlot(_ folder: URL, locale: String) throws -> (slot: Slot?, problems: [String], warnings: [String]) {
        let name = folder.lastPathComponent
        let files = try visibleItems(of: folder, folders: false)
        guard !files.isEmpty else { return (nil, [], []) }
        guard let type = try? GooglePlayImageType.parse(name) else {
            return (nil, ["[\(locale)] The folder '\(name)' is not an image type (see 'appitool google assets types')."], [])
        }
        let spec = type.spec
        var problems: [String] = []
        var warnings: [String] = []
        for file in files {
            let checked = check(file, spec: spec)
            let label = "[\(locale)] \(name)/\(file.lastPathComponent)"
            if let problem = checked.problem { problems.append("\(label): \(problem)") }
            if checked.hasAlpha && !spec.alphaAllowed {
                warnings.append("\(label): the PNG has an alpha channel; Google asks for images without transparency.")
            }
        }
        if files.count < spec.minCount || files.count > spec.maxCount {
            let allowed = spec.minCount == spec.maxCount ? "\(spec.maxCount)" : "\(spec.minCount)–\(spec.maxCount)"
            problems.append("[\(locale)] \(name)/ has \(files.count) image(s); Google needs \(allowed).")
        }
        return (Slot(locale: locale, type: type, files: files), problems, warnings)
    }

    /// Checks one image against Google's rules for its type (`google assets specs`).
    private static func check(_ file: URL, spec: GooglePlayImageSpec) -> (problem: String?, hasAlpha: Bool) {
        guard spec.fileExtensions.contains(file.pathExtension.lowercased()) else {
            return ("must be \(spec.fileExtensions.joined(separator: ", ")).", false)
        }
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe), let image = StoreImageHeader(data) else {
            return ("is not a readable PNG or JPEG.", false)
        }
        if let limit = spec.maxFileSize, data.count > limit {
            return ("is larger than \(limit / 1_048_576) MB.", image.hasAlpha)
        }
        let (width, height) = (image.width, image.height)
        if width < spec.minWidth || width > spec.maxWidth || height < spec.minHeight || height > spec.maxHeight {
            let allowed = spec.minWidth == spec.maxWidth && spec.minHeight == spec.maxHeight
                ? "\(spec.minWidth) x \(spec.minHeight)"
                : "\(spec.minWidth) x \(spec.minHeight) to \(spec.maxWidth) x \(spec.maxHeight)"
            return ("is \(width) x \(height); Google needs \(allowed).", image.hasAlpha)
        }
        if spec.kind == .screenshot, max(width, height) > 2 * min(width, height) {
            return ("is \(width) x \(height); the longer side can be at most twice the shorter one.", image.hasAlpha)
        }
        if spec.aspectRatio == "1:1", width != height {
            return ("is \(width) x \(height); it must be square.", image.hasAlpha)
        }
        return (nil, image.hasAlpha)
    }

    private static func subfolders(of folder: URL) throws -> [URL] { try visibleItems(of: folder, folders: true) }

    /// Folders or files in the order `google assets upload` uses.
    private static func visibleItems(of folder: URL, folders: Bool) throws -> [URL] {
        try FileManager.default
            .contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
            .filter { ((try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true) == folders }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}

/// Size and transparency of a PNG or JPEG, read from its header without decoding the image.
struct StoreImageHeader: Sendable, Equatable {
    let width: Int
    let height: Int
    let hasAlpha: Bool

    init?(_ data: Data) {
        // Index 0 is the first byte also when `data` is a slice.
        let start = data.startIndex
        func byte(_ index: Int) -> Int { Int(data[start + index]) }
        func number(_ index: Int, _ count: Int) -> Int { (0..<count).reduce(0) { $0 << 8 | byte(index + $1) } }

        if data.count >= 26, data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
            width = number(16, 4)
            height = number(20, 4)
            // Color type 4 is gray with alpha, 6 is RGB with alpha.
            hasAlpha = byte(25) == 4 || byte(25) == 6
        } else if data.starts(with: [0xFF, 0xD8, 0xFF]) {
            var index = 2
            var size: (width: Int, height: Int)?
            while index + 9 < data.count, byte(index) == 0xFF {
                let marker = byte(index + 1)
                if marker == 0xFF { index += 1; continue }
                // Every SOF marker holds the size; C4, C8 and CC are other segments.
                if (0xC0...0xCF).contains(marker), ![0xC4, 0xC8, 0xCC].contains(marker) {
                    size = (number(index + 7, 2), number(index + 5, 2))
                    break
                }
                let length = number(index + 2, 2)
                guard length >= 2 else { return nil }
                index += 2 + length
            }
            guard let size else { return nil }
            (width, height) = size
            hasAlpha = false
        } else {
            return nil
        }
        guard width > 0, height > 0 else { return nil }
    }
}
