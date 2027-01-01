import Foundation

/// What `swift package dump-package` prints about a `Package.swift`, as far as prebuilds need it.
struct SwiftPackageManifest: Decodable, Equatable, Sendable {
    struct Platform: Decodable, Equatable, Sendable { let platformName: String; let version: String }
    struct Trait: Decodable, Equatable, Sendable { let name: String; var enabledTraits: [String]? }

    struct Product: Decodable, Equatable, Sendable {
        let name: String
        let targets: [String]
        /// `library` with its linkage, `executable` or `plugin`.
        let type: [String: [String]?]

        var isLibrary: Bool { type["library"] != nil }
        var isDynamic: Bool { type["library"]??.contains("dynamic") == true }
    }

    struct Condition: Decodable, Equatable, Sendable {
        var platformNames: [String]?
        var config: String?
        var traits: [String]?

        var includesIOS: Bool { platformNames.map { $0.isEmpty || $0.contains("ios") } ?? true }
    }

    struct Dependency: Decodable, Equatable, Sendable {
        struct Bounds: Decodable, Equatable, Sendable { let lowerBound: String; let upperBound: String }
        struct Requirement: Decodable, Equatable, Sendable {
            var range: [Bounds]?
            var exact: [String]?
            var revision: [String]?
            var branch: [String]?
        }
        struct Remote: Decodable, Equatable, Sendable { let urlString: String }
        struct Location: Decodable, Equatable, Sendable { var remote: [Remote]? }

        let identity: String
        var nameForTargetDependencyResolutionOnly: String?
        var location: Location?
        /// Of a package in a folder of the project.
        var path: String?
        var requirement: Requirement?
        var traits: [Trait]?

        var url: String? { location?.remote?.first?.urlString }
        var hasOwnTraits: Bool { traits.map { $0.map(\.name) != ["default"] } ?? false }

        private enum CodingKeys: String, CodingKey { case identity, nameForTargetDependencyResolutionOnly, location, path, requirement, traits }

        /// The kind of the dependency is the key around it.
        init(from decoder: Decoder) throws {
            let kinds = try decoder.singleValueContainer().decode([String: [Content]].self)
            guard let content = kinds.values.first?.first else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "empty dependency"))
            }
            identity = content.identity.lowercased()
            nameForTargetDependencyResolutionOnly = content.nameForTargetDependencyResolutionOnly
            location = content.location
            path = content.path
            requirement = content.requirement
            traits = content.traits
        }

        private struct Content: Decodable {
            let identity: String
            let nameForTargetDependencyResolutionOnly: String?
            let location: Location?
            let path: String?
            let requirement: Requirement?
            let traits: [Trait]?
        }
    }

    enum TargetDependency: Decodable, Equatable, Sendable {
        case target(String, Condition?)
        case product(String, package: String?, hasAliases: Bool, Condition?)
        case byName(String, Condition?)

        private enum CodingKeys: String, CodingKey { case target, product, byName }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            func values(_ key: CodingKeys) throws -> UnkeyedDecodingContainer? {
                container.contains(key) ? try container.nestedUnkeyedContainer(forKey: key) : nil
            }
            if var list = try values(.product) {
                let name = try list.decode(String.self)
                let package = try list.decodeIfPresent(String.self)
                let aliases = try list.decodeIfPresent([String: String].self)
                self = .product(name, package: package, hasAliases: aliases?.isEmpty == false, try list.decodeIfPresent(Condition.self))
            } else if var list = try values(.target) {
                self = .target(try list.decode(String.self), try list.decodeIfPresent(Condition.self))
            } else {
                var list = try container.nestedUnkeyedContainer(forKey: .byName)
                self = .byName(try list.decode(String.self), try list.decodeIfPresent(Condition.self))
            }
        }

        var condition: Condition? {
            switch self {
            case let .target(_, condition), let .product(_, _, _, condition), let .byName(_, condition): condition
            }
        }
    }

    struct Setting: Decodable, Equatable, Sendable {
        let tool: String
        /// e.g. `linkedFramework`.
        let kind: String
        let value: String?
        let condition: Condition?

        private enum CodingKeys: String, CodingKey { case tool, kind, condition }
        private struct Kind: CodingKey {
            var stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            tool = try container.decode(String.self, forKey: .tool)
            condition = try container.decodeIfPresent(Condition.self, forKey: .condition)
            let kinds = try container.nestedContainer(keyedBy: Kind.self, forKey: .kind)
            kind = kinds.allKeys.first?.stringValue ?? ""
            // Some kinds have a list or nothing here. Those aren't needed.
            value = (try? kinds.decode([String: String].self, forKey: Kind(stringValue: kind)))?["_0"]
        }
    }

    struct Resource: Decodable, Equatable, Sendable {
        let path: String
        /// `process`, `copy` or `embedInCode`.
        let rule: String
        let localization: String?

        private enum CodingKeys: String, CodingKey { case path, rule }

        init(path: String, rule: String, localization: String? = nil) {
            (self.path, self.rule, self.localization) = (path, rule, localization)
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            path = try container.decode(String.self, forKey: .path)
            let rules = try container.decode([String: [String: String]].self, forKey: .rule)
            rule = rules.keys.first ?? "process"
            localization = rules.values.first?["localization"]
        }
    }

    struct Target: Decodable, Equatable, Sendable {
        let name: String
        /// `regular`, `binary`, `system`, `macro`, `plugin`, `executable` or `test`.
        let type: String
        var path: String?
        var publicHeadersPath: String?
        var url: String?
        var checksum: String?
        var exclude: [String]?
        let dependencies: [TargetDependency]
        var resources: [Resource]?
        var settings: [Setting]?
        var pluginUsages: [PluginUsage]?

        /// Name of its module: letters, digits and `_`.
        var module: String { String(name.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "_" }) }
    }

    struct PluginUsage: Decodable, Equatable, Sendable {
        let package: String?
        init(from decoder: Decoder) throws {
            let usage = try decoder.singleValueContainer().decode([String: [String?]].self)
            package = usage["plugin"].flatMap { $0.count > 1 ? $0[1] : nil }
        }
    }

    let name: String
    var defaultLocalization: String?
    var platforms: [Platform]?
    let products: [Product]
    let dependencies: [Dependency]
    let targets: [Target]
    var traits: [Trait]?

    /// Those that are on when nobody chooses others.
    var defaultTraits: Set<String> {
        let all = Dictionary((traits ?? []).map { ($0.name, $0.enabledTraits ?? []) }, uniquingKeysWith: { first, _ in first })
        var result: Set<String> = [], open = ["default"]
        while let next = open.popLast() { if result.insert(next).inserted { open += all[next] ?? [] } }
        return result
    }

    func isActive(_ dependency: TargetDependency) -> Bool {
        guard let condition = dependency.condition else { return true }
        let traits = condition.traits ?? []
        return condition.includesIOS && (traits.isEmpty || !defaultTraits.isDisjoint(with: traits))
    }

    /// - Parameter identity: names a folder that is used each time, because Swift leaves a lock file for each name.
    static func read(package folder: URL, identity: String) async throws -> SwiftPackageManifest {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("appitool-manifests/\(identity)")
        let output = try await ProcessRunner.run(
            "xcrun", arguments: ["swift", "package", "--package-path", folder.path, "--scratch-path", scratch.path, "dump-package"],
            outputLimit: 100 * 1024 * 1024
        )
        guard output.isSuccess, let start = output.stdout.firstIndex(of: "{") else {
            throw CommandError("\(folder.lastPathComponent)/Package.swift can't be read: \(output.stderr.suffix(500))")
        }
        return try JSONDecoder().decode(SwiftPackageManifest.self, from: Data(output.stdout[start...].utf8))
    }
}
