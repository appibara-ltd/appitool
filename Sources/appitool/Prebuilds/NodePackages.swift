import Foundation

/// An installed npm package.
struct NodePackage: Sendable {
    let name: String
    let version: String
    /// Without symbolic links, so pnpm's packages find their own dependencies.
    let folder: URL
    let dependencies: [String]
    /// A tool for some operating systems only: it differs between machines and is never compiled into a library.
    let isTool: Bool
}

/// Reads the installed packages, whichever package manager installed them. Hashing their files covers versions and
/// patches without reading lock files.
final class NodePackages {
    let root: URL
    private var folderNames: [String: Set<String>] = [:]
    private var packages: [String: NodePackage?] = [:]
    private var fileLists: [String: [String]] = [:]

    init(root: URL) {
        self.root = root.resolvingSymlinksInPath()
    }

    /// Finds a package as Node does: in the `node_modules` of the folder, then of each folder above it.
    func find(_ name: String, from folder: URL? = nil) -> NodePackage? {
        guard Self.isPackageName(name) else { return nil }
        var path = (folder ?? root).path
        while true {
            if !path.hasSuffix("/node_modules"), names(in: path).contains(name) {
                return package(at: URL(fileURLWithPath: "\(path)/node_modules/\(name)"))
            }
            guard path != "/", !path.isEmpty else { return nil }
            path = (path as NSString).deletingLastPathComponent
        }
    }

    func package(at url: URL) -> NodePackage? {
        let folder = url.resolvingSymlinksInPath()
        if let known = packages[folder.path] { return known }
        let package = Self.read(folder)
        packages[folder.path] = .some(package)
        return package
    }

    /// Whether the package has files that a native compiler reads.
    func isNative(_ package: NodePackage) -> Bool {
        !package.isTool && files(of: package).contains(where: PackageFiles.isNative)
    }

    /// Files of the package, listed once.
    func files(of package: NodePackage) -> [String] {
        if let known = fileLists[package.folder.path] { return known }
        let files = PackageFiles.list(package.folder)
        fileLists[package.folder.path] = files
        return files
    }

    private func names(in path: String) -> Set<String> {
        if let known = folderNames[path] { return known }
        let modules = "\(path)/node_modules"
        var result: Set<String> = []
        for entry in (try? FileManager.default.contentsOfDirectory(atPath: modules)) ?? [] where !entry.hasPrefix(".") {
            if entry.hasPrefix("@") {
                let scoped = (try? FileManager.default.contentsOfDirectory(atPath: "\(modules)/\(entry)")) ?? []
                result.formUnion(scoped.map { "\(entry)/\($0)" })
            } else {
                result.insert(entry)
            }
        }
        folderNames[path] = result
        return result
    }

    private static func isPackageName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && name.split(separator: "/").count == (name.hasPrefix("@") ? 2 : 1)
    }

    private static func read(_ folder: URL) -> NodePackage? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("package.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = json["name"] as? String
        else { return nil }
        let dependencies = ["dependencies", "optionalDependencies", "peerDependencies"]
            .flatMap { ((json[$0] as? [String: Any]) ?? [:]).keys }
        return NodePackage(
            name: name,
            version: json["version"] as? String ?? "0.0.0",
            folder: folder,
            dependencies: Set(dependencies).sorted(),
            isTool: json["os"] != nil
        )
    }
}

/// The files of a package as published, without what package managers and builds write into its folder.
enum PackageFiles {
    private static let ignoredFolders: Set<String> = [
        "node_modules", "build", "Pods", ".cxx", ".gradle", ".kotlin", ".git", ".rnrepo-cache",
        // JavaScript that Metro writes into react-native-worklets.
        ".worklets",
    ]
    private static let nativeExtensions: Set<String> = [
        "podspec", "gradle", "kts", "c", "cc", "cpp", "h", "hpp", "m", "mm", "swift", "java", "kt", "a", "so", "aar",
        "modulemap",
    ]

    /// `react-native-video` names its build folder `buildOutput_<hash>`.
    private static func isBuildOutput(_ folder: String) -> Bool {
        ignoredFolders.contains(folder) || folder.wholeMatch(of: /buildOutput_[0-9a-f]{32}/) != nil
    }

    static func isNative(_ path: String) -> Bool {
        nativeExtensions.contains((path as NSString).pathExtension) || isBuildFile(path)
    }

    /// Code that Xcode can compile. Android's own C++ doesn't count.
    static func isAppleSource(_ path: String) -> Bool {
        !path.hasPrefix("android/")
            && ["c", "cc", "cpp", "cxx", "m", "mm", "s", "swift"].contains((path as NSString).pathExtension.lowercased())
    }

    /// Files that name what the package is compiled with.
    static func isBuildFile(_ path: String) -> Bool {
        [".podspec", ".rb", ".gradle", ".gradle.kts", ".cmake", "CMakeLists.txt"].contains { path.hasSuffix($0) }
    }

    /// Paths relative to the folder, sorted.
    static func list(_ folder: URL) -> [String] {
        var result: [String] = []
        func visit(_ path: String, prefix: String) {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [] {
                if name == ".DS_Store" || name.hasPrefix(".bun-tag") || name == ".package-lock.json" { continue }
                let full = "\(path)/\(name)"
                // `lstat` directly: Foundation's attributes also look up owners and groups for each file.
                var info = stat()
                guard lstat(full, &info) == 0 else { continue }
                if info.st_mode & S_IFMT == S_IFDIR {
                    // React Native's prebuilt pods put their resource bundles at the top of the package.
                    if isBuildOutput(name) || (prefix.isEmpty && name.hasSuffix(".bundle")) { continue }
                    visit(full, prefix: "\(prefix)\(name)/")
                } else {
                    result.append(prefix + name)
                }
            }
        }
        visit(folder.path, prefix: "")
        return result.sorted()
    }

    /// Digest of all paths and contents.
    static func digest(_ folder: URL, files: [String]) throws -> String {
        var builder = DigestBuilder()
        for path in files {
            let file = folder.appendingPathComponent(path)
            builder.add(path)
            var info = stat()
            if lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK {
                builder.add("link \(try FileManager.default.destinationOfSymbolicLink(atPath: file.path))")
            } else if file.lastPathComponent == "AndroidManifest.xml" {
                // Some Gradle files remove this attribute from their own manifest during a build. The version of the
                // package covers it, and current Gradle plugins read the namespace from the Gradle file.
                builder.add(try String(contentsOf: file, encoding: .utf8).replacing(/package\s*=\s*"[^"]*"/, with: ""))
            } else {
                builder.add(try Data(contentsOf: file, options: .mappedIfSafe))
            }
        }
        return builder.finish()
    }

    /// Text of a build file without comment lines and links: the packages they name aren't used.
    static func code(_ file: URL) -> String {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return "" }
        return text.split(whereSeparator: \.isNewline)
            .filter { line in
                let start = line.drop(while: \.isWhitespace)
                return !start.hasPrefix("//") && !start.hasPrefix("#")
            }
            .joined(separator: "\n")
            .replacing(/https?:\/\/\S+/, with: "")
    }
}
