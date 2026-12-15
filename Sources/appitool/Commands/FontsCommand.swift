import ArgumentParser
import Compliance
import Foundation
import Rainbow

/// Prints the names stored inside font files: the family and style an app refers to, the full
/// name, the PostScript name iOS registers, and the `fontFamily` to use in React Native. Also says
/// when a font is one Apple designs, which the App Store refuses to see bundled (ITMS-91182), and,
/// with Apple's system fonts list (`apple-fonts.yaml` in the code rules), whether iOS, macOS and
/// tvOS offer each font. It only reads font files; it never downloads or changes one.
struct FontsCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "fonts",
        abstract: "Shows the names inside font files (family, style, PostScript name, React Native fontFamily) and flags fonts Apple designs.",
        discussion: """
        Reads .ttf, .otf, .ttc and .otc files, or every one of them under a folder (skipping .git, \
        node_modules, Pods and build folders unless you name such a folder yourself). The names come \
        from the file itself, so they are right even when the file name is not. With --code-rules (or \
        APPITOOL_COMPLIANCE_CODE_RULES) pointing at a folder that holds apple-fonts.yaml, each font also \
        shows whether iOS, macOS and tvOS install it (system), download it on request (downloadable), \
        keep it only for documents (document) or do not offer it.
        """
    )

    @Option(name: .shortAndLong, help: "Font file or folder to read (.ttf/.otf/.ttc/.otc; a folder is searched). Repeatable. Defaults to the current directory.")
    var file: [String] = []

    @Option(name: .long, help: "Code rules folder or git URL with apple-fonts.yaml, Apple's system fonts list, to show each font's iOS, macOS and tvOS availability. Defaults to APPITOOL_COMPLIANCE_CODE_RULES.")
    var codeRules: String?

    @Flag(name: .long, help: "Print the result as JSON.")
    var json: Bool = false

    /// One font file and its faces, as printed.
    struct FileReport: Encodable, Equatable {
        var path: String
        var format: String
        var problem: String?
        var faces: [FaceReport]
    }

    struct FaceReport: Encodable, Equatable {
        var family: String?
        var style: String?
        var legacyFamily: String?
        var fullName: String?
        var postScriptName: String?
        var vendorID: String?
        var copyright: String?
        var appleFont: String?
        var reactNativeFontFamily: String?
        /// Platform → `system`, `downloadable` or `document`, from Apple's system fonts list; empty when
        /// the list does not name the font, nil without the list.
        var applePlatforms: [String: String]?
    }

    func execute() async throws {
        let base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let list = try await Self.appleFonts(
            ComplianceCheckCommand.flagOrEnvironment(codeRules, environment: EnvLoader.value(for: ComplianceCheckCommand.codeRulesEnvironmentKey)),
            named: codeRules != nil, base: base
        )
        let reports = try Self.reports(file.isEmpty ? ["."] : file, base: base, list: list)
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            print(String(decoding: try encoder.encode(reports), as: UTF8.self))
            return
        }
        guard !reports.isEmpty else {
            Log("No .ttf, .otf, .ttc or .otc files found.".yellow)
            return
        }
        for line in Self.lines(reports) { print(line) }
        if list == nil, reports.contains(where: { $0.faces.contains { $0.appleFont != nil } }) {
            print("")
            print("Pass --code-rules with a folder holding apple-fonts.yaml to see where iOS, macOS and tvOS offer these fonts.".dim)
        }
    }

    /// Apple's system fonts list from the code rules folder or git URL, or nil when none is set. A folder
    /// without `apple-fonts.yaml` is an error when named with `--code-rules`, and no list when it comes
    /// from the environment (where it is the compliance check's folder).
    static func appleFonts(_ location: String?, named: Bool, base: URL) async throws -> AppleSystemFonts? {
        guard let location else { return nil }
        let fm = FileManager.default
        var directory = ComplianceCheckTask.resolve(location, from: base)
        var clone: URL?
        defer { if let clone { try? fm.removeItem(at: clone) } }
        let setting = named ? "--code-rules" : ComplianceCheckCommand.codeRulesEnvironmentKey
        if ComplianceCheckTask.isRemote(location) {
            let destination = fm.temporaryDirectory.appendingPathComponent("appitool-code-rules-\(UUID().uuidString)")
            clone = destination
            directory = try await ComplianceCheckTask.fetchFolder(location, setting: setting, what: "code rules", into: destination)
        }
        switch AppleSystemFonts.load(directory: directory) {
        case .success(let list?):
            return list
        case .success(nil):
            guard named else { return nil }
            throw CommandError("\(location) has no \(AppleSystemFonts.fileName).", hint: "Generate it with node scripts/update-apple-fonts.mjs --out <folder>/\(AppleSystemFonts.fileName).")
        case .failure(let error):
            throw CommandError("\(setting): \(error.message)")
        }
    }

    /// Folders a directory search does not enter, unless one is the folder named.
    static let skippedFolders: Set<String> = [".git", "node_modules", "Pods", "build", ".build", "DerivedData", "Carthage"]

    /// The font files under the paths, in the order given and then by path.
    static func fontFiles(_ paths: [String], base: URL) throws -> [(display: String, url: URL)] {
        let fm = FileManager.default
        var out: [(display: String, url: URL)] = []
        for path in paths {
            let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : base.appendingPathComponent(path).standardizedFileURL
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
                throw CommandError("\(path) does not exist.")
            }
            guard isDirectory.boolValue else {
                out.append((path, url))
                continue
            }
            var found: [(String, URL)] = []
            let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [])
            while let item = enumerator?.nextObject() as? URL {
                let name = item.lastPathComponent
                if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    if skippedFolders.contains(name) { enumerator?.skipDescendants() }
                    continue
                }
                guard FontFile.isFontFile(name) else { continue }
                let relative = String(item.standardizedFileURL.path.dropFirst(url.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let display = path == "." ? relative : (path as NSString).appendingPathComponent(relative)
                found.append((display, item))
            }
            out += found.sorted { $0.0.utf8.lexicographicallyPrecedes($1.0.utf8) }
        }
        return out
    }

    static func reports(_ paths: [String], base: URL, list: AppleSystemFonts? = nil) throws -> [FileReport] {
        try fontFiles(paths, base: base).map { file in
            let contents = FontFile.read(file.url)
            return FileReport(
                path: file.display,
                format: contents.format.rawValue,
                problem: contents.problem,
                faces: contents.faces.map { face in
                    FaceReport(
                        family: face.family,
                        style: face.style,
                        legacyFamily: face.legacyFamily == face.family ? nil : face.legacyFamily,
                        fullName: face.fullName,
                        postScriptName: face.postScriptName,
                        vendorID: face.vendorID,
                        copyright: face.copyright,
                        appleFont: face.appleMarker,
                        reactNativeFontFamily: face.postScriptName ?? face.family,
                        applePlatforms: list.map { list in
                            (list.entry(for: face)?.availability ?? [:]).mapValues(\.rawValue)
                        }
                    )
                }
            )
        }
    }

    static func lines(_ reports: [FileReport]) -> [String] {
        var lines: [String] = []
        for report in reports {
            lines.append("")
            lines.append("🔤 " + report.path.bold + " (\(report.format))".dim)
            if let problem = report.problem {
                lines.append("  " + problem.yellow)
            }
            let stem = ((report.path as NSString).lastPathComponent as NSString).deletingPathExtension
            for (index, face) in report.faces.enumerated() {
                let indent = report.faces.count > 1 ? "    " : "  "
                if report.faces.count > 1 { lines.append("  Font \(index + 1) of \(report.faces.count)".dim) }
                lines.append(indent + "Family: ".dim + (face.family ?? "—").bold + "   Style: ".dim + (face.style ?? "—"))
                if let legacy = face.legacyFamily { lines.append(indent + "Legacy family: ".dim + legacy) }
                lines.append(indent + "Full name: ".dim + (face.fullName ?? "—"))
                lines.append(indent + "PostScript name: ".dim + (face.postScriptName ?? "—").cyan)
                if let family = face.reactNativeFontFamily {
                    var hint = indent + "React Native fontFamily: ".dim + "\"\(family)\"".green
                    if report.faces.count == 1, stem != family {
                        hint += " (rename the file to \(family).\((report.path as NSString).pathExtension) so Android, which looks fonts up by file name, finds it under the same name)".dim
                    }
                    lines.append(hint)
                }
                if let platforms = face.applePlatforms {
                    lines.append(indent + "Apple platforms: ".dim + platformSummary(platforms))
                }
                if let marker = face.appleFont {
                    lines.append(indent + "⚠️  A font Apple designs (\(marker)). App Store Connect flags bundled copies as ITMS-91182 and refuses such uploads from 2027-10-01 (TN3214).".yellow)
                }
            }
        }
        return lines
    }

    /// `iOS system · macOS downloadable · tvOS not offered`, or that Apple's list does not name the font.
    static func platformSummary(_ platforms: [String: String]) -> String {
        guard !platforms.isEmpty else { return "not on Apple's system fonts list".dim }
        return AppleSystemFonts.shownPlatforms.map { platform in
            guard let status = platforms[platform] else { return "\(platform) " + "not offered".dim }
            return "\(platform) " + (status == AppleSystemFonts.Availability.system.rawValue ? status.green : status)
        }.joined(separator: " · ")
    }
}
