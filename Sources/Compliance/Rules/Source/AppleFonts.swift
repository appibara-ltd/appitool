import Foundation

/// The font files committed to the project (`.ttf`, `.otf`, `.ttc`, `.otc`, also inside asset
/// catalogs), each read for the markers that make it a font Apple designed: the App Store refuses
/// an app that bundles one from 2027-10-01 (ITMS-91182) and warns before. The file's name does not
/// matter, only what is inside it, as with App Store Connect's own check. Fonts under `android/`
/// never reach an iOS build and are left out; silent when the project has no font file. With Apple's
/// system fonts list in the code rules (`apple-fonts.yaml`), each font's detail line also says
/// whether iOS, macOS and tvOS offer it. The check only reports: it never changes a font file.
struct AppleFontBundled: PrecheckRule {
    static let id = RuleID.appleFontBundled
    static let scope = RuleScope.source

    /// One font file and what it holds.
    struct Font {
        var path: String
        var contents: FontFile.Contents
    }

    static func fonts(_ files: FileIndex) -> [Font] {
        files.find(from: ".", type: .file)
            .filter { FontFile.isFontFile($0) && !isAndroidOnly($0) }
            .map { Font(path: VendoredSDKPrivacy.label($0), contents: FontFile.read(files.url(for: $0))) }
    }

    static func isAndroidOnly(_ path: String) -> Bool {
        let parts = VendoredSDKPrivacy.label(path).split(separator: "/")
        return parts.first == "android"
    }

    /// `path: PostScriptName (marker)` for each Apple face, one line per face; with Apple's system
    /// fonts list, followed by where the list says the font is available.
    static func appleLines(_ path: String, _ contents: FontFile.Contents, list: AppleSystemFonts = AppleSystemFonts()) -> [String] {
        contents.faces.compactMap { face in
            guard let marker = face.appleMarker else { return nil }
            let line = "\(path): \(name(face)) (\(marker))"
            return list.isEmpty ? line : "\(line); \(list.note(for: face))"
        }
    }

    /// `path: PostScriptName; Apple's list: …` for each face without Apple's markers that Apple's
    /// system fonts list names: fonts the platforms already offer, for information.
    static func listedLines(_ path: String, _ contents: FontFile.Contents, list: AppleSystemFonts) -> [String] {
        contents.faces.compactMap { face in
            guard face.appleMarker == nil, let entry = list.entry(for: face) else { return nil }
            return "\(path): \(name(face)); Apple's list: \(AppleSystemFonts.summary(entry))"
        }
    }

    static func name(_ face: FontFile.Face) -> String {
        face.postScriptName ?? face.fullName ?? face.family ?? "unnamed font"
    }

    func evaluate(_ context: ScanContext) -> [Finding] {
        let fonts = Self.fonts(context.files)
        guard !fonts.isEmpty else { return [] }
        var out = output(context)
        let list = context.appleFonts
        let apple = fonts.flatMap { Self.appleLines($0.path, $0.contents, list: list) }
        let listed = fonts.flatMap { Self.listedLines($0.path, $0.contents, list: list) }
        let unreadable = fonts.compactMap { font in font.contents.problem.map { "\(font.path): \($0)" } }
        if !apple.isEmpty {
            let files = Set(apple.map { $0.components(separatedBy: ": ").first ?? $0 })
            let first = fonts.first { files.contains($0.path) }?.path
            let message = "2.1 Apple fonts — \(files.count) bundled font file(s) hold a font Apple designs (such as SF Pro or New York). App Store Connect flags them as ITMS-91182"
            if AppleFontPolicy.isRefused(at: context.now) {
                out.fail(message + " and refuses the upload (TN3214)", file: first)
            } else {
                out.warn(message + " and refuses such uploads from 2027-10-01 (TN3214)", file: first)
            }
            out.detail((apple + listed + unreadable).joined(separator: "\n"))
        } else if !unreadable.isEmpty {
            out.warn("2.1 Apple fonts — \(unreadable.count) of \(fonts.count) font file(s) could not be read as TrueType or OpenType; App Store font validation reads every font file and may reject them", file: unreadable.first?.components(separatedBy: ": ").first)
            out.detail((unreadable + listed).joined(separator: "\n"))
        } else {
            out.pass("2.1 Apple fonts — none of the \(fonts.count) font file(s) is a font Apple designs")
            out.detail(listed.joined(separator: "\n"))
        }
        return out.findings
    }
}
