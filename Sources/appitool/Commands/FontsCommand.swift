import ArgumentParser
import Compliance
import Foundation
import Rainbow

/// Prints the names stored inside font files: the family and style an app refers to, the full
/// name, the PostScript name iOS registers, and the `fontFamily` to use in React Native. Also says
/// when a font is one Apple designs, which the App Store refuses to see bundled (ITMS-91182).
struct FontsCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "fonts",
        abstract: "Shows the names inside font files (family, style, PostScript name, React Native fontFamily) and flags fonts Apple designs.",
        discussion: """
        Reads .ttf, .otf, .ttc and .otc files, or every one of them under a folder (skipping .git, \
        node_modules, Pods and build folders unless you name such a folder yourself). The names come \
        from the file itself, so they are right even when the file name is not.
        """
    )

    @Option(name: .shortAndLong, help: "Font file or folder to read (.ttf/.otf/.ttc/.otc; a folder is searched). Repeatable. Defaults to the current directory.")
    var file: [String] = []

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
    }

    func execute() async throws {
        let base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let reports = try Self.reports(file.isEmpty ? ["."] : file, base: base)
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

    static func reports(_ paths: [String], base: URL) throws -> [FileReport] {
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
                        reactNativeFontFamily: face.postScriptName ?? face.family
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
                if let marker = face.appleFont {
                    lines.append(indent + "⚠️  A font Apple designs (\(marker)). The App Store refuses uploads that bundle it from 2027-10-01 (ITMS-91182); use the system font instead.".yellow)
                }
            }
        }
        return lines
    }
}
