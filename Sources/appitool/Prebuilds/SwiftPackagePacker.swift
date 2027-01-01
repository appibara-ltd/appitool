import Foundation

/// Makes a package with compiled code out of one that Xcode has compiled. It keeps its name, products, targets, headers
/// and resources, so that apps and other packages can't tell the difference.
struct SwiftPackagePacker {
    /// What Xcode made for devices or for simulators.
    struct Build: Sendable {
        let sdk: String
        let products: URL
        let moduleMaps: URL

        init(derived: URL, sdk: String) throws {
            let all = derived.appendingPathComponent("Build/Products")
            let names = (try? FileManager.default.contentsOfDirectory(atPath: all.path)) ?? []
            guard let name = names.first(where: { $0.hasSuffix("-\(sdk)") }) else { throw CommandError("Xcode compiled nothing for \(sdk).") }
            self.sdk = sdk
            products = all.appendingPathComponent(name)
            moduleMaps = derived.appendingPathComponent("Build/Intermediates.noindex/GeneratedModuleMaps-\(sdk)")
        }

        func object(of target: SwiftPackageManifest.Target) -> URL? {
            [target.name, target.module].map { products.appendingPathComponent("\($0).o") }.first { FileManager.default.fileExists(atPath: $0.path) }
        }
        func swiftModule(_ module: String) -> URL { products.appendingPathComponent("\(module).swiftmodule") }
    }

    let graph: SwiftPackageGraph
    let pins: [SwiftPackagePin]
    let builds: [Build]
    let checkouts: URL
    let work: URL

    private static let sources: Set<String> = ["swift", "c", "m", "mm", "cc", "cpp", "cxx", "s"]
    private static let cxxSources: Set<String> = ["mm", "cc", "cpp", "cxx"]
    private static let headers: Set<String> = ["h", "hh", "hpp", "hxx", "inc", "inl", "ipp", "def", "modulemap", ""]
    /// Xcode takes these without a line in the manifest.
    private static let ownResources: Set<String> = ["xcassets", "xcstrings", "storyboard", "xib", "nib", "lproj"]
    private static let compiledResources: Set<String> = ["metal", "xcdatamodel", "xcdatamodeld", "xcmappingmodel"]

    static func quoted(_ text: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return (try? encoder.encode(text)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
    }

    /// - Returns: why it can't be prebuilt, or `nil` when the package is in `folder`.
    func pack(_ pin: SwiftPackagePin, use: SwiftPackageGraph.Use, manifest: SwiftPackageManifest, to folder: URL) async throws -> String? {
        let fm = FileManager.default
        let source = checkouts.appendingPathComponent(pin.name).resolvingSymlinksInPath()
        let targets = manifest.targets.filter { use.targets.contains($0.name) }
        guard targets.contains(where: { $0.type == "regular" }) else { return "it is already compiled" }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)

        var lines: [String] = []
        for target in targets {
            let name = Self.quoted(target.name)
            guard let path = Self.path(of: target, in: source) else {
                guard let url = target.url, let checksum = target.checksum else { return "the folder of \(target.name) can't be found" }
                lines.append("    .binaryTarget(name: \(name), url: \(Self.quoted(url)), checksum: \(Self.quoted(checksum))),")
                continue
            }
            let base = source.appendingPathComponent(path).standardized, copy = folder.appendingPathComponent(path).standardized
            switch target.type {
            case "binary", "system":
                try fm.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
                if !fm.fileExists(atPath: copy.path) { try fm.copyItem(at: base, to: copy) }
                lines.append("    .\(target.type == "binary" ? "binaryTarget" : "systemLibrary")(name: \(name), path: \(Self.quoted(path))),")
            default:
                switch try await pack(target, at: path, base: base, copy: copy, source: source, folder: folder, manifest: manifest, use: use) {
                case let .success(line): lines += line
                case let .failure(reason): return reason.text
                }
            }
        }
        // Xcode wants every product that a manifest names, also those only unused parts of a package need.
        let isPacked = { (product: SwiftPackageManifest.Product) in Set(product.targets).isSubset(of: use.targets) }
        let libraries = manifest.products.filter { $0.isLibrary && !$0.isDynamic }
        if !libraries.allSatisfy(isPacked) {
            try write("typedef int appitool_unused;\n", to: folder.appendingPathComponent("appitool/unused/unused.c"))
            try write("", to: folder.appendingPathComponent("appitool/unused/include/\(Self.unusedModule(pin)).h"))
            lines.append("    .target(name: \"\(Self.unusedModule(pin))\", path: \"appitool/unused\"),")
        }
        let products = libraries.map { product in
            let targets = isPacked(product) ? product.targets : [Self.unusedModule(pin)]
            return "    .library(name: \(Self.quoted(product.name)), targets: [\(targets.map(Self.quoted).joined(separator: ", "))]),"
        }
        var header = "name: \(Self.quoted(manifest.name)), "
        if let language = manifest.defaultLocalization { header += "defaultLocalization: \(Self.quoted(language)), " }
        if let platform = manifest.platforms?.first(where: { $0.platformName == "ios" }) { header += "platforms: [.iOS(\(Self.quoted(platform.version)))], " }
        let dependencies = manifest.dependencies.filter { use.needs[$0.identity] != nil }.compactMap(Self.line)
        try write("""
        // swift-tools-version: 6.0
        import PackageDescription
        let package = Package(\(header)products: [
        \(products.joined(separator: "\n"))
        ], dependencies: [
        \(dependencies.joined(separator: "\n"))
        ], targets: [
        \(lines.joined(separator: "\n"))
        ])

        """, to: folder.appendingPathComponent("Package.swift"))
        return nil
    }

    private struct Reason: Error { let text: String }

    private func pack(
        _ target: SwiftPackageManifest.Target, at path: String, base: URL, copy: URL, source: URL, folder: URL,
        manifest: SwiftPackageManifest, use: SwiftPackageGraph.Use
    ) async throws -> Result<[String], Reason> {
        let fm = FileManager.default
        func no(_ text: String) -> Result<[String], Reason> { .failure(Reason(text: text)) }
        let settings = (target.settings ?? []).filter { $0.tool == "linker" }
        guard !settings.contains(where: { $0.value == nil }) else { return no("\(target.name) has linker flags of its own") }
        let excluded = (target.exclude ?? []).map { base.appendingPathComponent($0).standardized.path }
        let files = Self.files(in: base).filter { file in !excluded.contains { file.path == $0 || file.path.hasPrefix($0 + "/") } }
        func isIn(_ types: Set<String>, _ file: URL) -> Bool { types.contains(file.pathExtension.lowercased()) }
        if let file = files.first(where: { file in file.pathComponents.contains { Self.compiledResources.contains(($0 as NSString).pathExtension) } }) {
            return no("\(target.name) has files that are compiled into the app: \(file.lastPathComponent)")
        }
        try fm.createDirectory(at: copy, withIntermediateDirectories: true)

        // Code
        let module = target.module
        let isSwift = fm.fileExists(atPath: builds[0].swiftModule(module).path)
        var objects: [(sdk: String, file: URL)] = [], digests: [String] = []
        for build in builds {
            guard let object = build.object(of: target) else { return no("Xcode made no file of \(target.name)") }
            objects.append((build.sdk, object))
            digests.append(try PrebuildFolder.checksum(object).0)
        }
        // The name changes with the code, so that Xcode doesn't keep the older one.
        let digest = DigestBuilder.digest(digests.joined(separator: " ")).prefix(16)
        let code = "appitool/\(module)-\(digest)"
        for object in objects {
            let made = folder.appendingPathComponent("\(code)/\(object.sdk)")
            try fm.createDirectory(at: made, withIntermediateDirectories: true)
            try fm.copyItem(at: object.file.resolvingSymlinksInPath(), to: made.appendingPathComponent("code.o"))
            try write(Self.assembler, to: made.appendingPathComponent("as"))
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: made.appendingPathComponent("as").path)
        }
        // Not a C file: Xcode's compilation cache takes those, and fails with an assembler of ours.
        try write("// \(code)\n", to: copy.appendingPathComponent("appitool_\(module).s"))
        if isSwift {
            // Only the Swift version that made a module can read it, and that is part of the fingerprint. Not as an xcframework:
            // Xcode would list it in the app for the App Store as a library that nobody signed.
            for build in builds {
                let modules = folder.appendingPathComponent("\(Self.modules)/\(build.sdk)")
                try fm.createDirectory(at: modules, withIntermediateDirectories: true)
                let copy = modules.appendingPathComponent("\(module).swiftmodule")
                try fm.copyItem(at: build.swiftModule(module), to: copy)
                try? fm.removeItem(at: copy.appendingPathComponent("Project"))
            }
        }

        // Headers
        var headers = target.publicHeadersPath ?? "include"
        if isSwift {
            headers = "appitool-include"
            let name = "\(module)-Swift.h", folder = copy.appendingPathComponent(headers)
            let header = (try? Data(contentsOf: builds[0].moduleMaps.appendingPathComponent(name))) ?? Data()
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try header.write(to: folder.appendingPathComponent(name))
            try write("module \(module) {\n  header \"\(name)\"\n  export *\n}\n", to: folder.appendingPathComponent("module.modulemap"))
        } else {
            let publicFolder = base.appendingPathComponent(headers).standardized
            try copyHeaders(Self.files(in: publicFolder).filter { isIn(Self.headers, $0) }, source: source, to: folder)
            // Xcode wants the folder, also when it is empty.
            try fm.createDirectory(at: copy.appendingPathComponent(headers), withIntermediateDirectories: true)
        }

        // Resources
        var resources = (target.resources ?? []).filter { $0.rule != "embedInCode" }
        let declared = (target.resources ?? []).map { base.appendingPathComponent($0.path).standardized.path }
        for file in files {
            // The folder itself, e.g. `Media.xcassets`, not each file in it.
            var parts = file.path.dropFirst(base.path.count).split(separator: "/").map(String.init)
            guard let index = parts.firstIndex(where: { Self.ownResources.contains(($0 as NSString).pathExtension) }) else { continue }
            parts.removeSubrange((index + 1)...)
            let path = parts.joined(separator: "/"), full = base.appendingPathComponent(path).path
            if !declared.contains(where: { full == $0 || full.hasPrefix($0 + "/") }), !resources.contains(where: { $0.path == path }) {
                resources.append(.init(path: path, rule: "process"))
            }
        }
        for resource in resources {
            let from = base.appendingPathComponent(resource.path), to = copy.appendingPathComponent(resource.path)
            try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !fm.fileExists(atPath: to.path) { try fm.copyItem(at: from.resolvingSymlinksInPath(), to: to) }
        }
        let bundle = builds[0].products.appendingPathComponent("\(manifest.name)_\(target.name).bundle")
        guard fm.fileExists(atPath: bundle.path) == !resources.isEmpty else { return no("the resources of \(target.name) can't be told") }

        // Manifest
        var dependencies: [String] = []
        for dependency in target.dependencies where manifest.isActive(dependency) {
            if let own = SwiftPackageGraph.ownTarget(of: dependency, manifest) {
                if use.targets.contains(own) { dependencies.append(".target(name: \(Self.quoted(own)))") }
            } else if let owner = graph.owner(of: dependency, manifest), pins.contains(where: { $0.identity == owner.identity }) {
                dependencies.append(".product(name: \(Self.quoted(owner.product)), package: \(Self.quoted(owner.identity)))")
            }
        }
        var linker = settings.map { ".\($0.kind)(\(Self.quoted($0.value ?? ""))\(Self.when($0.condition)))" }
        if files.contains(where: { isIn(Self.cxxSources, $0) }) { linker.append(".linkedLibrary(\"c++\")") }
        // Xcode makes a framework of a package that several frameworks need. It links ours like C code, and wouldn't look
        // where Swift has the libraries that make new features work on older systems.
        if isSwift { linker.append(".unsafeFlags([\"-L\(Self.swiftLibraries)\"])") }
        let rules = resources.map { resource in
            let localization = resource.localization.map { ", localization: .\($0)" } ?? ""
            return ".\(resource.rule)(\(Self.quoted(resource.path))\(localization))"
        }
        return .success(["""
            .target(
                name: \(Self.quoted(target.name)), dependencies: [\(dependencies.joined(separator: ", "))], path: \(Self.quoted(path)),
                sources: ["appitool_\(module).s"], resources: [\(rules.joined(separator: ", "))], publicHeadersPath: \(Self.quoted(headers)),
                cSettings: [.unsafeFlags(["-fno-integrated-as", "-B\(Self.packageFolder)/\(code)/\(Self.sdk)"])],
                linkerSettings: [\(linker.joined(separator: ", "))]
            ),
        """])
    }

    /// Folder in a package with its Swift modules, by SDK.
    static let modules = "appitool/modules"

    /// Clang runs this in place of its assembler, and gets the code that was compiled before. To Xcode, the package is
    /// then like one with source. As a library, its code would get into each framework that uses it, and exist several times.
    private static let assembler = #"""
    #!/bin/sh
    while [ $# -gt 0 ]; do
      [ "$1" = -o ] && out=$2
      shift
    done
    exec /bin/cp "$(dirname "$0")/code.o" "$out"

    """#

    /// Copies headers to the same places, and those they name in quotes: some public ones only lead to another file.
    private func copyHeaders(_ headers: [URL], source: URL, to folder: URL) throws {
        let fm = FileManager.default
        var open = headers, seen: Set<String> = []
        while let header = open.popLast()?.standardized {
            guard header.path.hasPrefix(source.path + "/"), seen.insert(header.path).inserted,
                  let data = try? Data(contentsOf: header) else { continue }
            let to = folder.appendingPathComponent(String(header.path.dropFirst(source.path.count + 1)))
            if !fm.fileExists(atPath: to.path) {
                try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: to)
            }
            // A link names files beside the file it leads to.
            let folders = Set([header, header.resolvingSymlinksInPath()].map { $0.deletingLastPathComponent() })
            for match in String(decoding: data, as: UTF8.self).matches(of: /(?m)^[ \t]*#[ \t]*(?:include|import)[ \t]+"([^"\n]+)"/) {
                open += folders.map { $0.appendingPathComponent(String(match.1)) }
            }
        }
    }

    /// Also those behind links, which some packages use for their headers.
    private static func files(in folder: URL) -> [URL] {
        let fm = FileManager.default
        var result: [URL] = []
        func visit(_ folder: URL, parents: Set<String>) {
            let real = folder.resolvingSymlinksInPath().path
            guard !parents.contains(real) else { return }
            for name in ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() where !name.hasPrefix(".") {
                let file = folder.appendingPathComponent(name)
                var isFolder: ObjCBool = false
                guard fm.fileExists(atPath: file.path, isDirectory: &isFolder) else { continue }
                if isFolder.boolValue { visit(file, parents: parents.union([real])) } else { result.append(file) }
            }
        }
        visit(folder, parents: [])
        return result
    }

    /// Where the files of a target are: as its manifest says, or in one of the usual folders.
    private static func path(of target: SwiftPackageManifest.Target, in source: URL) -> String? {
        if let path = target.path { return (path as NSString).standardizingPath }
        if target.type == "binary" { return nil }
        let usual = ["Sources", "Source", "src", "srcs"].map { "\($0)/\(target.name)" }
        // Since Swift 5.9, the only target of a package may use the folder itself.
        return (usual + ["Sources"]).first { FileManager.default.fileExists(atPath: source.appendingPathComponent($0).path) }
    }

    private static func when(_ condition: SwiftPackageManifest.Condition?) -> String {
        guard let condition else { return "" }
        // The file is for iOS only.
        if !condition.includesIOS { return ", .when(platforms: [.linux])" }
        return condition.config.map { ", .when(configuration: .\($0))" } ?? ""
    }

    private static func unusedModule(_ pin: SwiftPackagePin) -> String {
        "appitool_unused_" + String(pin.identity.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "_" })
    }

    private func write(_ text: String, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    // MARK: - Dependencies

    /// One line for each package, which `linking` finds again.
    private static func line(_ dependency: SwiftPackageManifest.Dependency) -> String? {
        guard let url = dependency.url, let requirement = dependency.requirement else { return nil }
        let version: String
        if let range = requirement.range?.first { version = "\(quoted(range.lowerBound))..<\(quoted(range.upperBound))" }
        else if let exact = requirement.exact?.first { version = "exact: \(quoted(exact))" }
        else if let revision = requirement.revision?.first { version = "revision: \(quoted(revision))" }
        else if let branch = requirement.branch?.first { version = "branch: \(quoted(branch))" }
        else { return nil }
        return "    .package(url: \(quoted(url)), \(version)), // \(dependency.identity)"
    }

    /// These stand for what is known only when an app is built. Build variables aren't allowed there.
    private static let swiftLibraries = "appitool-swift-libraries", packageFolder = "appitool-package-folder", sdk = "appitool-sdk"

    /// Where a package is, and what it is used for.
    struct Place {
        let folder: String
        let sdk: String
        /// Swift's own libraries for that SDK.
        let swiftLibraries: String
    }

    /// Names the packages that are prebuilt in this build by their folders beside this one, and fills in the place.
    static func linking(_ manifest: String, to folders: [String: String], at place: Place) -> String {
        func inside(_ text: String) -> String { String(quoted(text).dropFirst().dropLast()) }
        return manifest.components(separatedBy: "\n").map { line in
            if line.contains(".unsafeFlags(") {
                return line.replacingOccurrences(of: "\"-L\(swiftLibraries)\"", with: quoted("-L" + place.swiftLibraries))
                    .replacingOccurrences(of: "/\(sdk)\"", with: "/\(place.sdk)\"")
                    .replacingOccurrences(of: "\"-B\(packageFolder)/", with: "\"-B\(inside(place.folder))/")
            }
            guard line.hasPrefix("    .package(url: "), let range = line.range(of: ", // ", options: .backwards),
                  let folder = folders[String(line[range.upperBound...])] else { return line }
            return "    .package(path: \(quoted("../\(folder)"))),"
        }.joined(separator: "\n")
    }
}
