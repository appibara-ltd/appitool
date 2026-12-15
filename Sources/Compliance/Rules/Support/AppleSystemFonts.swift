import Foundation

/// Apple's system fonts list, as the code rules' `apple-fonts.yaml` gives it: for each font, whether
/// iOS, macOS, tvOS and watchOS install it with the OS (`system`), download it when an app asks
/// (`downloadable`) or keep it only so documents open (`document`). A platform the list does not
/// name does not offer the font. `scripts/update-apple-fonts.mjs` regenerates the file from
/// https://developer.apple.com/fonts/system-fonts/.
///
/// The list only informs: it says where a bundled font is already available, and nothing here
/// downloads, replaces or removes a font.
public struct AppleSystemFonts: Sendable, Equatable {
    public enum Availability: String, Sendable, Equatable, Codable, CaseIterable {
        case system, downloadable, document
    }

    public static let fileName = "apple-fonts.yaml"
    /// The platforms the list may name, in the order they are shown.
    public static let platforms = ["iOS", "macOS", "tvOS", "watchOS"]
    /// The platforms the checks and `appitool fonts` print.
    public static let shownPlatforms = ["iOS", "macOS", "tvOS"]

    public struct Entry: Sendable, Equatable {
        /// The font's full name, as the list gives it.
        public var name: String
        /// Platform → availability; platforms that do not offer the font are absent.
        public var availability: [String: Availability]

        public init(name: String, availability: [String: Availability]) {
            self.name = name
            self.availability = availability
        }
    }

    public let entries: [Entry]
    let byName: [String: Int]

    public init(_ entries: [Entry] = []) {
        self.entries = entries
        var byName: [String: Int] = [:]
        for (index, entry) in entries.enumerated() { byName[Self.key(entry.name)] = byName[Self.key(entry.name)] ?? index }
        self.byName = byName
    }

    public var isEmpty: Bool { entries.isEmpty }

    static func key(_ name: String) -> String {
        name.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The entry for a face: by its full name, else its family and style, else its family alone
    /// when the style is Regular (the list names regular faces by family, such as `Helvetica Neue`).
    public func entry(for face: FontFile.Face) -> Entry? {
        var names: [String] = []
        if let full = face.fullName { names.append(full) }
        for family in [face.family, face.legacyFamily].compactMap({ $0 }) {
            if let style = face.style {
                names.append("\(family) \(style)")
                if style.lowercased() == "regular" { names.append(family) }
            } else {
                names.append(family)
            }
        }
        for name in names {
            if let index = byName[Self.key(name)] { return entries[index] }
        }
        return nil
    }

    /// `iOS system, macOS downloadable, tvOS not offered` for the shown platforms.
    public static func summary(_ entry: Entry) -> String {
        shownPlatforms.map { "\($0) \(entry.availability[$0]?.rawValue ?? "not offered")" }.joined(separator: ", ")
    }

    /// What the list says about a face, for a check's detail line: its platforms, or that the list
    /// does not name it.
    public func note(for face: FontFile.Face) -> String {
        guard let entry = entry(for: face) else { return "not on Apple's system fonts list" }
        return "Apple's list: " + Self.summary(entry)
    }

    // MARK: Loading

    /// The list in `directory`, or nil when the folder has no `apple-fonts.yaml`.
    public static func load(directory: URL) -> Result<AppleSystemFonts?, CodeRules.LoadError> {
        let url = directory.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return .success(nil) }
        do {
            return .success(try load(url))
        } catch let error as CodeRules.LoadError {
            return .failure(error)
        } catch {
            return .failure(CodeRules.LoadError(message: "\(error)"))
        }
    }

    static func load(_ url: URL) throws -> AppleSystemFonts {
        let name = url.lastPathComponent
        func failure(_ text: String) -> CodeRules.LoadError { CodeRules.LoadError(message: "\(name) does not pass: \(text)") }
        guard let top = try CodeRules.yaml(url) as? [String: Any] else { throw failure("expected a mapping with fonts") }
        if let extra = top.keys.sorted().first(where: { !["fonts", "source", "fetched"].contains($0) }) { throw failure("unknown key \(extra)") }
        guard let list = top["fonts"] as? [Any], !list.isEmpty else { throw failure("fonts must be a non-empty list") }
        var entries: [Entry] = []
        var problems: [String] = []
        for (index, item) in list.enumerated() {
            guard let font = item as? [String: Any], let fontName = font["name"] as? String, !fontName.isEmpty else {
                problems.append("fonts.\(index): expected a mapping with a name")
                continue
            }
            var availability: [String: Availability] = [:]
            for (key, value) in font where key != "name" {
                guard platforms.contains(key) else {
                    problems.append("\(fontName): unknown key \(key)")
                    continue
                }
                guard let text = value as? String, let status = Availability(rawValue: text) else {
                    problems.append("\(fontName): \(key) must be system, downloadable or document")
                    continue
                }
                availability[key] = status
            }
            entries.append(Entry(name: fontName, availability: availability))
        }
        if !problems.isEmpty {
            let shown = problems.prefix(5).joined(separator: "; ")
            throw failure(problems.count > 5 ? "\(shown); and \(problems.count - 5) more" : shown)
        }
        return AppleSystemFonts(entries)
    }
}
