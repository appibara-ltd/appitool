import Foundation

/// `rnrepo.config.json`: the libraries rnrepo's plugins leave to the app, for both platforms or for each.
struct RnrepoConfig {
    static let fileName = "rnrepo.config.json"

    enum List: String {
        case deny = "denyList"
        case allow = "allowList"
    }

    let url: URL
    /// `nil` when the project has no such file.
    private let json: [String: Any]?

    init(root: URL) throws {
        url = root.appendingPathComponent(Self.fileName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            json = nil
            return
        }
        guard let json = try? JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else {
            throw CommandError("\(Self.fileName) isn't valid JSON.")
        }
        self.json = json
    }

    var exists: Bool { json != nil }

    /// The names for a platform, or `nil` when the list isn't set for it.
    func list(_ list: List, _ platform: PrebuildPlatform) -> [String]? {
        switch value(list) {
        case let names as [String]: names
        case let platforms as [String: Any]: platforms[platform.rawValue] as? [String]
        default: nil
        }
    }

    /// The file's content with `names` left to the app as well. rnrepo allows only one of the two lists.
    func leaving(_ names: [String], toAppOn platform: PrebuildPlatform) throws -> Data {
        var result = json ?? [:]
        let kind: List = list(.allow, platform) == nil ? .deny : .allow
        let current = list(kind, platform) ?? []
        // One list for both platforms becomes one for each, so the other platform keeps its own.
        var platforms: [String: Any] = [:]
        if let both = value(kind) as? [String] {
            for each in PrebuildPlatform.allCases { platforms[each.rawValue] = both }
        } else if let each = value(kind) as? [String: Any] {
            platforms = each
        }
        platforms[platform.rawValue] = kind == .allow
            ? current.filter { !names.contains($0) }
            : Set(current).union(names).sorted()
        result[key(kind)] = platforms
        return try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// rnrepo also reads the lowercase spelling.
    private func key(_ list: List) -> String {
        json?[list.rawValue] == nil && json?[list.rawValue.lowercased()] != nil ? list.rawValue.lowercased() : list.rawValue
    }

    private func value(_ list: List) -> Any? { json?[key(list)] }
}
