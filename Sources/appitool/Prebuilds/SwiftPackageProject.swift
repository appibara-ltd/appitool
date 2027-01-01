import Foundation
import PathKit
import XcodeProj

/// One entry of `Package.resolved`: the exact version of a package.
struct SwiftPackagePin: Equatable, Sendable {
    /// Lowercase name that Swift Package Manager knows it by.
    let identity: String
    let location: String
    let version: String?
    let revision: String?

    /// Name of its repository, and of its folder in the checkouts.
    var name: String {
        let last = location.split(whereSeparator: { $0 == "/" || $0 == ":" }).last.map(String.init) ?? identity
        return last.hasSuffix(".git") ? String(last.dropLast(4)) : last
    }

    var shownVersion: String { version ?? revision.map { String($0.prefix(7)) } ?? "0" }

    var input: FingerprintInput {
        FingerprintInput(
            label: Self.label(identity), digest: DigestBuilder.digest(location, version ?? "", revision ?? ""), version: shownVersion
        )
    }

    static func label(_ identity: String) -> String { "package \(identity)" }

    /// - Returns: `nil` for a file of a format that isn't known.
    static func read(_ data: Data) -> [SwiftPackagePin]? {
        struct File: Decodable {
            struct Pin: Decodable {
                struct State: Decodable { var version: String?; var revision: String? }
                let identity: String
                let location: String
                let state: State
            }
            let pins: [Pin]
        }
        return (try? JSONDecoder().decode(File.self, from: data))?.pins.map {
            SwiftPackagePin(identity: $0.identity.lowercased(), location: $0.location, version: $0.state.version, revision: $0.state.revision)
        }
    }
}

/// The Swift packages of an Xcode project or workspace, and what its app takes from them. Downloads nothing.
struct SwiftPackageProject: Equatable, Sendable {
    /// `.xcworkspace` or `.xcodeproj`.
    let container: URL
    let resolved: Data
    let pins: [SwiftPackagePin]
    /// Products that the app or a package inside the project uses, by package.
    let products: [String: Set<String>]
    /// Packages that must keep their source, with the reason.
    let fromSource: [String: String]

    static func resolvedFile(of container: URL) -> URL {
        let workspace = container.pathExtension == "xcodeproj" ? container.appendingPathComponent("project.xcworkspace") : container
        return workspace.appendingPathComponent("xcshareddata/swiftpm/Package.resolved")
    }

    /// `nil` when the project has no Swift packages from elsewhere.
    static func load(_ container: URL) async throws -> SwiftPackageProject? {
        let container = container.resolvingSymlinksInPath()
        guard let resolved = try? Data(contentsOf: resolvedFile(of: container)) else { return nil }
        guard let pins = SwiftPackagePin.read(resolved) else {
            throw CommandError("Package.resolved has an old format.", hint: "Resolve the packages again in a current Xcode.")
        }
        guard !pins.isEmpty else { return nil }

        var found = Found()
        try found.read(container)
        guard found.traits.isEmpty else {
            throw CommandError("the project chooses traits of a package (\(found.traits.sorted().joined(separator: ", "))), which prebuilds don't support yet")
        }
        guard found.otherPlatforms.isEmpty else {
            throw CommandError("a target for another platform uses Swift packages (\(found.otherPlatforms.sorted().joined(separator: ", ")))")
        }

        // Packages in folders of the project are compiled with the app. They can use others.
        var manifests: [String: SwiftPackageManifest] = [:]
        var open = found.localPackages
        while let folder = open.popLast() {
            let identity = folder.lastPathComponent.lowercased()
            guard manifests[identity] == nil else { continue }
            let manifest = try await SwiftPackageManifest.read(package: folder, identity: identity)
            manifests[identity] = manifest
            open += manifest.dependencies.compactMap(\.path).map { URL(fileURLWithPath: $0) }
        }

        var graph = SwiftPackageGraph(manifests: manifests)
        for (url, products) in found.products {
            let identity = SwiftPackagePin(identity: "", location: url, version: nil, revision: nil).name.lowercased()
            for product in products { graph.add(product: product, of: identity) }
        }
        var unnamed: Set<String> = []
        for product in found.unnamedProducts {
            guard let (identity, _) = manifests.first(where: { $0.value.products.contains { $0.name == product } }) else {
                unnamed.insert(product)
                continue
            }
            graph.add(product: product, of: identity)
        }
        unnamed.formUnion(graph.unknown)
        guard unnamed.isEmpty else {
            throw CommandError("the project doesn't say which package it takes \(unnamed.sorted().joined(separator: ", ")) from")
        }

        let folders = Dictionary(pins.map { ($0.name.lowercased(), $0.identity) }, uniquingKeysWith: { first, _ in first })
        var fromSource: [String: String] = [:]
        for name in found.checkouts { if let identity = folders[name.lowercased()] { fromSource[identity] = "a build script or setting of the app uses its files" } }
        for (identity, use) in graph.uses where manifests[identity] != nil {
            for package in use.fromSource { fromSource[package] = "a macro or plugin of the app needs it" }
        }
        for url in found.plugins { fromSource[SwiftPackagePin(identity: "", location: url, version: nil, revision: nil).name.lowercased()] = "the app uses its plugin" }
        return SwiftPackageProject(
            container: container, resolved: resolved, pins: pins.sorted { $0.identity < $1.identity },
            products: graph.uses.filter { manifests[$0.key] == nil }.mapValues(\.products), fromSource: fromSource
        )
    }

    /// What the files of the project say.
    private struct Found {
        /// By address of the package.
        var products: [String: Set<String>] = [:]
        var unnamedProducts: Set<String> = []
        var plugins: Set<String> = []
        var localPackages: [URL] = []
        var traits: Set<String> = []
        var otherPlatforms: Set<String> = []
        /// Folders in the checkouts that a script or setting names.
        var checkouts: Set<String> = []

        mutating func read(_ container: URL) throws {
            if container.pathExtension == "xcodeproj" { return try read(project: container) }
            for url in try SwiftPackageWorkspace.files(of: container) {
                if url.pathExtension == "xcodeproj" {
                    if FileManager.default.fileExists(atPath: url.path) { try read(project: url) }
                } else {
                    addLocal(url)
                }
            }
        }

        private mutating func addLocal(_ folder: URL) {
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent("Package.swift").path) {
                localPackages.append(folder.resolvingSymlinksInPath())
            }
        }

        private mutating func read(project url: URL) throws {
            let text = try String(contentsOf: url.appendingPathComponent("project.pbxproj"), encoding: .utf8)
            for match in text.matches(of: #/isa = XCRemoteSwiftPackageReference;[^{}]*repositoryURL = "?([^";]+)"?;[^{}]*\{[^{}]*\};\s*traits = /#) {
                traits.insert(String(match.1))
            }
            for match in text.matches(of: /checkouts\/([\w.\-]+)/) { checkouts.insert(String(match.1)) }

            let project = try XCodeTasks.loadXcodeProj(at: Path(url.path)).pbxproj
            let source = Path(url.deletingLastPathComponent().path)
            for package in project.projects.flatMap(\.localPackages) { addLocal(URL(fileURLWithPath: (source + package.relativePath).string)) }
            for file in project.fileReferences where file.lastKnownFileType == "wrapper" || file.lastKnownFileType == "folder" {
                if let path = try? file.fullPath(sourceRoot: source) { addLocal(URL(fileURLWithPath: path.string)) }
            }

            let projectPlatforms = Self.platforms(project.projects.first?.buildConfigurationList)
            for target in project.nativeTargets {
                for product in target.dependencies.compactMap(\.product) {
                    if let url = product.package?.repositoryURL { plugins.insert(url) }
                }
                guard let used = target.packageProductDependencies, !used.isEmpty,
                      target.productType != .unitTestBundle, target.productType != .uiTestBundle else { continue }
                let platforms = Self.platforms(target.buildConfigurationList) ?? projectPlatforms ?? ["iphoneos"]
                if !platforms.contains(where: { $0.hasPrefix("iphone") || $0 == "auto" }) { otherPlatforms.insert(target.name) }
                for product in used {
                    if let url = product.package?.repositoryURL {
                        products[url, default: []].insert(product.productName)
                    } else {
                        unnamedProducts.insert(product.productName)
                    }
                }
            }
        }

        private static func platforms(_ list: XCConfigurationList?) -> [String]? {
            let settings = list?.buildConfigurations.map(\.buildSettings) ?? []
            func texts(_ key: String) -> [String] {
                settings.compactMap { settings in
                    switch settings[key] {
                    case let .string(text): text
                    case let .array(items): items.joined(separator: " ")
                    case nil: nil
                    }
                }.flatMap { $0.split(separator: " ").map(String.init) }
            }
            let supported = texts("SUPPORTED_PLATFORMS").filter { !$0.contains("$") }
            if !supported.isEmpty { return supported }
            let sdk = texts("SDKROOT")
            return sdk.isEmpty ? nil : sdk
        }
    }
}

/// A workspace beside the project that adds the prebuilt packages. Xcode takes a package in a workspace instead of the
/// one of the same name that the project or another package asks for.
enum SwiftPackageWorkspace {
    static func files(of workspace: URL) throws -> [URL] {
        func collect(_ elements: [XCWorkspaceDataElement]) -> [URL] {
            elements.flatMap { element -> [URL] in
                switch element {
                case let .file(file): [URL(fileURLWithPath: file.location.path)]
                case let .group(group), let .fileSystemSynchronizedGroup(group): collect(group.children)
                }
            }
        }
        return collect(try absolute(workspace))
    }

    /// The content of a workspace with full paths, so that it works from another folder.
    private static func absolute(_ workspace: URL) throws -> [XCWorkspaceDataElement] {
        let folder = workspace.deletingLastPathComponent()
        func url(_ location: XCWorkspaceDataElementLocationType, in group: URL) -> URL? {
            switch location {
            case let .absolute(path): URL(fileURLWithPath: path)
            case let .container(path), let .current(path): path.isEmpty ? folder : folder.appendingPathComponent(path)
            case let .group(path): path.isEmpty ? group : group.appendingPathComponent(path)
            case .developer, .other: nil
            }
        }
        func convert(_ elements: [XCWorkspaceDataElement], in group: URL) -> [XCWorkspaceDataElement] {
            elements.compactMap { element in
                switch element {
                case let .file(file):
                    return url(file.location, in: group).map { .file(.init(location: .absolute($0.standardized.path))) }
                case let .group(child), let .fileSystemSynchronizedGroup(child):
                    guard let url = url(child.location, in: group) else { return nil }
                    let copy = XCWorkspaceDataGroup(
                        location: .absolute(url.standardized.path), name: child.name, children: convert(child.children, in: url)
                    )
                    if case .group = element { return .group(copy) }
                    return .fileSystemSynchronizedGroup(copy)
                }
            }
        }
        return convert(try XCWorkspace(path: Path(workspace.path)).data.children, in: folder)
    }

    /// - Parameter packages: folders of the prebuilt packages.
    static func write(_ workspace: URL, for project: SwiftPackageProject, packages: [URL]) throws {
        let fm = FileManager.default
        let isProject = project.container.pathExtension == "xcodeproj"
        let content = isProject ? [.file(.init(location: .absolute(project.container.path)))] : try absolute(project.container)
        try? fm.removeItem(at: workspace)
        if !isProject {
            // Its schemes and settings.
            try fm.createDirectory(at: workspace, withIntermediateDirectories: true)
            for name in ["xcshareddata", "xcuserdata"] where fm.fileExists(atPath: project.container.appendingPathComponent(name).path) {
                try fm.copyItem(at: project.container.appendingPathComponent(name), to: workspace.appendingPathComponent(name))
            }
        }
        try write(workspace, content: content, resolved: project.resolved, packages: packages)
    }

    static func write(_ workspace: URL, content: [XCWorkspaceDataElement], resolved: Data, packages: [URL]) throws {
        let file = SwiftPackageProject.resolvedFile(of: workspace)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try resolved.write(to: file)
        let packages = packages.sorted { $0.path < $1.path }
        let data = XCWorkspaceData(children: content + packages.map { .file(.init(location: .absolute($0.path))) })
        try data.write(path: Path(workspace.appendingPathComponent("contents.xcworkspacedata").path), override: true)
    }
}
