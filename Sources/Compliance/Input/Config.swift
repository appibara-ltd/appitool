import Foundation

/// `.compliance.json`: optional settings for the layout and the checks.
///
/// Keys: `iosSourceDir`, `storeAssetsDir`, `xcstringsPath`, `reviewPrepNotes`,
/// `paywallGlobs` (array), `locales` (array), `disclosureKeys.subscription`, `disclosureKeys.trial`,
/// `optionalChecks.familyControls`, `sdkRequirements` (see `SDKRequirements`), and `demoLogin` (read only with `--demo-login`, see
/// `RuntimeReview.DemoLogin`).
/// A missing or unreadable file behaves like an empty one; `"auto"` means "detect it".
public struct PrecheckConfig: Sendable {
    public static let defaultFileName = ".compliance.json"

    public let raw: JSONValue?
    /// Where the config was read from, when a file was found.
    public let path: String?
    /// How messages name the config file.
    public var displayName: String = PrecheckConfig.defaultFileName
    /// Whether path settings (`iosSourceDir`, `storeAssetsDir`, `xcstringsPath`,
    /// `reviewPrepNotes`) may point outside the scanned project. True for a config the user
    /// named (`--config`); false for the project's own `.compliance.json`, which may come from
    /// a cloned repository nobody has reviewed.
    public var allowsPathsOutsideProject: Bool = true

    public init(raw: JSONValue? = nil, path: String? = nil) {
        self.raw = raw
        self.path = path
    }

    /// Reads a config file. Returns an empty config and a notice when the file is not valid JSON.
    public static func load(from url: URL) -> (config: PrecheckConfig, notice: String?) {
        guard let data = FileManager.default.contents(atPath: url.path) else {
            return (PrecheckConfig(), nil)
        }
        do {
            return (PrecheckConfig(raw: try JSONValue.parse(data), path: url.path), nil)
        } catch {
            return (PrecheckConfig(), "config \(url.path) is not valid JSON; using auto-detection")
        }
    }

    func lookup(_ keyPath: [String]) -> JSONValue? {
        var current = raw
        for key in keyPath {
            current = current?[key]
        }
        return current
    }

    /// The value as text, or nil when absent, null, false, empty or `"auto"`.
    public func string(_ keyPath: String...) -> String? {
        guard let value = lookup(keyPath) else { return nil }
        if value == .null || value == .bool(false) { return nil }
        guard let text = value.rawText, !text.isEmpty, text != "auto" else { return nil }
        return text
    }

    /// True only for `true`.
    public func bool(_ keyPath: String...) -> Bool {
        guard let value = lookup(keyPath) else { return false }
        return value.rawText == "true"
    }

    /// The elements of an array value as text, or nil when the value is not an array.
    public func array(_ keyPath: String...) -> [String]? {
        guard let items = lookup(keyPath)?.arrayValue else { return nil }
        return items.map { $0.rawText ?? "null" }
    }
}
