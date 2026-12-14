import Foundation

/// A String Catalog (`.xcstrings`) read as JSON.
public struct StringCatalog: Sendable {
    public let json: JSONValue

    public static func load(_ path: String, files: FileIndex) -> StringCatalog? {
        guard let text = files.text(path), let json = try? JSONValue.parse(Data(text.utf8)) else { return nil }
        return StringCatalog(json: json)
    }

    /// `.strings | has(key)`
    public func hasKey(_ key: String) -> Bool {
        guard case .object(let members)? = json["strings"] else { return false }
        return members.contains { $0.key == key }
    }

    /// `.strings."key".localizations | (has(a) or has(b) …)`
    public func hasLocalization(key: String, locales: [String]) -> Bool {
        guard case .object(let members)? = json["strings"]?[key]?["localizations"] else { return false }
        return members.contains { locales.contains($0.key) }
    }

    /// Every string key, in byte order.
    public var keys: [String] {
        guard case .object(let members)? = json["strings"] else { return [] }
        return members.map(\.key)
    }
}
