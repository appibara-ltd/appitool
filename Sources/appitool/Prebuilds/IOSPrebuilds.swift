import Foundation

/// Compiles React Native's iOS libraries in a clone of the project, and puts the stored files into the clone an app is
/// built in. rnrepo's CocoaPods plugin takes them in place of the libraries' source.
struct IOSPrebuilds {
    let project: ReactNativePrebuilds
    let folder: PrebuildFolder

    private static let platform = PrebuildPlatform.ios
    static let sdks = ["iphoneos", "iphonesimulator"]

    init(project: ReactNativePrebuilds) {
        self.project = project
        folder = PrebuildFolder(url: AppitoolPaths.prebuildsDirectory(platform: Self.platform.rawValue))
    }

    /// What is missing in the project's setup for rnrepo, or `nil` when builds can use prebuilt files.
    var missingSetup: String? {
        guard project.packages.find("@rnrepo/build-tools") != nil else {
            return "the package @rnrepo/build-tools isn't installed"
        }
        let podfile = PackageFiles.code(project.root.appendingPathComponent("ios/Podfile"))
        guard podfile.contains("@rnrepo/build-tools/cocoapods-plugin"), podfile.contains("rnrepo_post_install") else {
            return "ios/Podfile doesn't load rnrepo's CocoaPods plugin"
        }
        return nil
    }

    static let setupHint = "Set up rnrepo for iOS as its README says: https://www.npmjs.com/package/@rnrepo/build-tools"

    // MARK: - Clone

    /// The project, or the workspace above it when the packages are installed there.
    func cloneRoot() throws -> URL {
        let root = project.root.path
        let packages = project.reactNative.folder.path.components(separatedBy: "/node_modules/")[0]
        if packages == root || packages.hasPrefix(root + "/") { return project.root }
        guard root.hasPrefix(packages + "/") else {
            throw CommandError("React Native is installed outside the project, in \(packages).")
        }
        return URL(fileURLWithPath: packages)
    }

    /// For compiling libraries: without the pods, which are installed in another way, and without the app's secrets.
    func cloneToCompile(in work: URL) throws -> ProjectClone {
        let original = try cloneRoot()
        let secrets = Set([original, project.root]).flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
                .filter { $0.hasPrefix(".env") }.map { folder.appendingPathComponent($0) }
        }
        let ios = project.root.appendingPathComponent("ios")
        return try ProjectClone(of: original, to: work, skip: secrets + [
            original.appendingPathComponent(".git"), ios.appendingPathComponent("Pods"), ios.appendingPathComponent("build"),
        ])
    }

    /// For building the app, which can need all files.
    func cloneToBuild(in work: URL) throws -> ProjectClone {
        try ProjectClone(of: cloneRoot(), to: work, skip: [project.root.appendingPathComponent("ios/build")])
    }

    /// The folder of a library in the clone. One that is linked from elsewhere has none, and must not be changed.
    private func folder(of library: ReactNativePrebuilds.Library, in clone: ProjectClone) throws -> URL {
        guard let url = clone.url(of: library.folder) else {
            throw CommandError("\(library.name) is linked from outside the project: \(library.folder.resolvingSymlinksInPath().path)")
        }
        return url
    }

    // MARK: - Compile

    enum Linkage: String { case `static`, dynamic }

    struct CompileResult {
        /// Finished files by library.
        var files: [String: URL] = [:]
        /// Output of the builds that failed.
        var failures: [String] = []
    }

    /// Compiles `missing` in the clone. A library that fails doesn't stop the others.
    func compile(
        _ missing: [PrebuildUnit], of units: [PrebuildUnit], libraries: [ReactNativePrebuilds.Library],
        clone: ProjectClone, work: URL, configuration: String, silent: Bool
    ) async throws -> CompileResult {
        let native = libraries.filter { $0.pod != nil }
        for library in native { _ = try folder(of: library, in: clone) }
        guard let root = clone.url(of: project.root) else { throw CommandError("The clone of the project is incomplete.") }
        let config = try NativeConfig(root: root)
        var result = CompileResult()

        func build(_ group: [PrebuildUnit], without: [String], linkage: Linkage) async throws {
            let targets = group.compactMap { unit in native.first { $0.name == unit.name }.map { (unit: unit, library: $0) } }
            guard !targets.isEmpty else { return }
            try config.write(without: without)
            try await installPods(
                in: root, environment: ["USE_FRAMEWORKS": linkage.rawValue, "DISABLE_RNREPO": "1"], silent: silent
            )
            let products = work.appendingPathComponent("products-\(linkage.rawValue)")
            for sdk in Self.sdks {
                let output = try await ProcessRunner.stream(
                    "xcodebuild",
                    arguments: Self.compileArguments(
                        pods: targets.compactMap(\.library.pod), configuration: configuration, sdk: sdk, linkage: linkage, products: products,
                        clone: clone.folder
                    ),
                    workingDirectory: root.appendingPathComponent("ios").path, style: silent ? .silent : .rawStdout
                )
                if !output.isSuccess { result.failures.append(output.stdout + output.stderr) }
            }
            for (unit, library) in targets {
                result.files[unit.name] = try await pack(
                    unit, pod: library.pod ?? "", source: try folder(of: library, in: clone), products: products, configuration: configuration,
                    linkage: linkage, work: work
                )
            }
            // Gigabytes, and the next group needs none of it.
            try? FileManager.default.removeItem(at: products)
        }

        let withApp = units.filter { $0.skipReason != nil }.map(\.name)
        let isDynamic = { (unit: PrebuildUnit) in PrebuildRules.isDynamicOnIOS(unit.name) }
        try await build(missing.filter { !isDynamic($0) }, without: withApp, linkage: .static)
        for unit in missing where isDynamic(unit) {
            try await build([unit], without: native.map(\.name).filter { $0 != unit.name }, linkage: .dynamic)
        }
        return result
    }

    /// Raise `ReactNativePrebuilds.recipeVersion` when a change here changes the result.
    static func compileArguments(
        pods: [String], configuration: String, sdk: String, linkage: Linkage, products: URL, clone: URL
    ) -> [String] {
        // The clone is gone when the library is used, and its path would differ in each file.
        let clang = "$(inherited) -ffile-prefix-map=\(clone.path)=."
        return ["-project", "Pods/Pods.xcodeproj"] + pods.flatMap { ["-target", $0] } + [
            "-configuration", configuration, "-sdk", sdk, "-parallelizeTargets", "-quiet",
            // The others are finished when one fails.
            "-IDEBuildingContinueBuildingAfterErrors=YES",
            "BUILD_DIR=\(products.path)", "SYMROOT=\(products.path)", "OBJROOT=\(products.path)/obj",
            "MODULE_CACHE_DIR=\(products.path)/modules",
            "ARCHS=arm64", "ONLY_ACTIVE_ARCH=NO",
        ] + (linkage == .static ? ["MACH_O_TYPE=staticlib"] : []) + [
            "BUILD_LIBRARY_FOR_DISTRIBUTION=YES",
            // The interfaces of libraries that mix Swift with C++ fail this check. Apps can use them.
            "OTHER_SWIFT_FLAGS=$(inherited) -no-verify-emitted-module-interface -file-prefix-map \(clone.path)=.",
            "OTHER_CFLAGS=\(clang)", "OTHER_CPLUSPLUSFLAGS=\(clang)",
            // With it, a library holds the compiler's own format instead of compiled code.
            "LLVM_LTO=NO",
            // Most of the size. Crash reports still have the names of functions.
            "GCC_GENERATE_DEBUGGING_SYMBOLS=NO",
            "SKIP_INSTALL=NO", "CODE_SIGNING_ALLOWED=NO", "COMPILER_INDEX_STORE_ENABLE=NO", "build",
        ]
    }

    /// One file of a library: its framework for devices and simulators, and its fonts and privacy files in `resources`.
    private func pack(
        _ unit: PrebuildUnit, pod: String, source: URL, products: URL, configuration: String, linkage: Linkage, work: URL
    ) async throws -> URL? {
        let fm = FileManager.default
        let folders = Self.sdks.map { products.appendingPathComponent("\(configuration)-\($0)/\(pod)") }
        let frameworks = folders.compactMap { folder in
            ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).first { $0.pathExtension == "framework" }
        }.filter { fm.fileExists(atPath: $0.appendingPathComponent($0.deletingPathExtension().lastPathComponent).path) }
        guard frameworks.count == Self.sdks.count else { return nil }
        if linkage == .dynamic {
            for framework in frameworks { try Self.addPrivateHeaders(of: source, to: framework.appendingPathComponent("Headers")) }
        }

        let content = work.appendingPathComponent("pack/\(unit.id)")
        defer { try? fm.removeItem(at: content) }
        try fm.createDirectory(at: content, withIntermediateDirectories: true)
        let name = frameworks[0].deletingPathExtension().lastPathComponent
        let made = try await ProcessRunner.run(
            "xcodebuild",
            // Swift can't compile the interface of a library that uses C++, so the compiled module stays in it. Only the
            // Swift version that made it can read it, and that is part of the fingerprint.
            arguments: ["-create-xcframework"] + (linkage == .dynamic ? ["-allow-internal-distribution"] : [])
                + frameworks.flatMap { ["-framework", $0.path] }
                + ["-output", content.appendingPathComponent("\(name).xcframework").path]
        )
        guard made.isSuccess else { throw CommandError("No xcframework could be made of \(unit.name): \(made.stderr.suffix(1000))") }
        for bundle in try fm.contentsOfDirectory(at: folders[0], includingPropertiesForKeys: nil) where bundle.pathExtension == "bundle" {
            let resources = content.appendingPathComponent("resources")
            try fm.createDirectory(at: resources, withIntermediateDirectories: true)
            try fm.copyItem(at: bundle, to: resources.appendingPathComponent(bundle.lastPathComponent))
        }
        let zip = work.appendingPathComponent("\(unit.fileName).zip")
        let packed = try await ProcessRunner.run("zip", arguments: ["-q", "-r", "-y", "-X", zip.path, "."], workingDirectory: content.path)
        guard packed.isSuccess else { throw CommandError("\(unit.name) could not be packed: \(packed.stderr.suffix(1000))") }
        return zip
    }

    /// Public headers include some that aren't public. A library compiled with the app needs them too.
    private static func addPrivateHeaders(of source: URL, to headers: URL) throws {
        for path in PackageFiles.list(source) where path.hasPrefix("cpp/") || path.hasPrefix("apple/") || path.hasPrefix("ios/") {
            let from = source.appendingPathComponent(path), to = headers.appendingPathComponent(from.lastPathComponent)
            if ["h", "hpp"].contains(from.pathExtension), !FileManager.default.fileExists(atPath: to.path) {
                try FileManager.default.copyItem(at: from, to: to)
            }
        }
    }

    // MARK: - Use

    /// Puts the files into the clone and installs its pods. rnrepo's plugin then downloads what its server has.
    /// - Parameter server: the libraries rnrepo's server may supply.
    /// - Returns: the files that came from there.
    func install(
        _ units: [PrebuildUnit], server: Set<String>, libraries: [ReactNativePrebuilds.Library], clone: ProjectClone, work: URL
    ) async throws -> [PrebuildServer.File] {
        try await place(units, server: server, libraries: libraries, clone: clone)
        let hook = work.appendingPathComponent("pods.rb"), list = work.appendingPathComponent("server.jsonl")
        try Self.hook.write(to: hook, atomically: true, encoding: .utf8)
        guard let root = clone.url(of: project.root) else { return [] }
        let own = Set(units.map(\.name))
        try await installPods(in: root, environment: [
            "APPITOOL_PODS_HOOK": hook.path, "APPITOOL_PODS_SERVER_LIST": list.path,
            "APPITOOL_PODS_OWN": libraries.filter { own.contains($0.name) }.compactMap(\.pod).joined(separator: ","),
        ], silent: true)
        // It uses a library only when the server has it for Debug and for Release.
        let complete = try libraries.filter { library in
            guard server.contains(library.name), !own.contains(library.name), library.pod != nil else { return false }
            let cache = try folder(of: library, in: clone).appendingPathComponent(".rnrepo-cache")
            return ["Debug", "Release"].allSatisfy { name in
                let files = try? FileManager.default.contentsOfDirectory(atPath: cache.appendingPathComponent(name).path)
                return files?.contains { $0.hasSuffix(".xcframework") } == true
            }
        }.compactMap(\.pod)
        return PrebuildServer.read(list).filter { complete.contains($0.library) }
    }

    /// Puts the files where rnrepo's plugin looks for what it has downloaded before.
    func place(
        _ units: [PrebuildUnit], server: Set<String>, libraries: [ReactNativePrebuilds.Library], clone: ProjectClone
    ) async throws {
        let fm = FileManager.default
        guard let root = clone.url(of: project.root) else { throw CommandError("The clone of the project is incomplete.") }
        for library in libraries where library.pod != nil {
            // rnrepo keeps what is there, whatever its version.
            if let folder = clone.url(of: library.folder) { try? fm.removeItem(at: folder.appendingPathComponent(".rnrepo-cache")) }
        }
        for unit in units {
            guard let library = libraries.first(where: { $0.name == unit.name }) else { continue }
            let target = try folder(of: library, in: clone)
            // It wants both, and picks one by the settings of the build. Both get the file for this build.
            let release = target.appendingPathComponent(".rnrepo-cache/Release")
            try fm.createDirectory(at: release, withIntermediateDirectories: true)
            let unpacked = try await ProcessRunner.run("unzip", arguments: ["-q", folder.zip(unit.fileName).path, "-d", release.path])
            guard unpacked.isSuccess else { throw CommandError("\(unit.fileName).zip can't be unpacked: \(unpacked.stderr.suffix(500))") }
            let resources = release.appendingPathComponent("resources")
            for bundle in (try? fm.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil)) ?? [] {
                let to = target.appendingPathComponent(bundle.lastPathComponent)
                try? fm.removeItem(at: to)
                try fm.moveItem(at: bundle, to: to)
            }
            try? fm.removeItem(at: resources)
            try fm.copyItem(at: release, to: target.appendingPathComponent(".rnrepo-cache/Debug"))
        }
        // rnrepo looks for all others on its server.
        let used = Set(units.map(\.name)).union(server)
        let others = libraries.filter { $0.pod != nil && !used.contains($0.name) }.map(\.name)
        let config = try RnrepoConfig(root: root)
        try config.leaving(others, toAppOn: Self.platform).write(to: config.url, options: .atomic)
    }

    /// Loaded into CocoaPods. A prebuilt dynamic library of ours has all its headers in its framework, and CocoaPods
    /// would link the public ones a second time. It also notes what rnrepo's plugin takes from its server.
    static let hook = #"""
    module AppitoolPrebuilds
      def run_podfile_pre_install_hooks
        pod_targets.each do |target|
          next if target.should_build? || !DYNAMIC.include?(target.name) || !OWN.include?(target.name)
          target.root_spec.attributes_hash.delete('public_header_files')
        end
        super
      end
      DYNAMIC = ['NitroModules'].freeze
      OWN = ENV['APPITOOL_PODS_OWN'].to_s.split(',').freeze
    end
    module AppitoolServerList
      def download_file(spec)
        path = super
        if path
          require 'digest'
          require 'json'
          uri = build_artifact_url(spec)
          line = JSON.generate(library: spec[:package], name: File.basename(uri), sha256: Digest::SHA256.file(path).hexdigest, uri: uri)
          File.open(ENV['APPITOOL_PODS_SERVER_LIST'], 'a') { |file| file.syswrite(line + "\n") }
        end
        path
      end
    end
    added = []
    trace = TracePoint.new(:end) do |point|
      next unless point.self.is_a?(Class)
      case point.self.name
      when 'Pod::Installer'
        if !added.include?(:installer) && point.self.method_defined?(:install!)
          point.self.prepend(AppitoolPrebuilds)
          added << :installer
        end
      when 'CocoapodsRnrepo::Downloader'
        point.self.singleton_class.prepend(AppitoolServerList)
        added << :server
      end
      trace.disable if added.length == 2
    end
    trace.enable
    """#

    /// Runs `pod install`, with Bundler when the project has a Gemfile and its gems are installed.
    private func installPods(in root: URL, environment: [String: String], silent: Bool) async throws {
        let script = #"""
        [ -n "$APPITOOL_PODS_HOOK" ] && unset DISABLE_RNREPO && export RUBYOPT="${RUBYOPT:+$RUBYOPT }-r$APPITOOL_PODS_HOOK"
        export LANG="${LANG:-en_US.UTF-8}"
        if RUBYOPT= bundle check >/dev/null 2>&1; then exec bundle exec pod install; else exec pod install; fi
        """#
        let output = try await ProcessRunner.stream(
            "/bin/sh", arguments: ["-c", script + "\n"], workingDirectory: root.appendingPathComponent("ios").path,
            environment: environment, style: silent ? .silent : .rawStdout
        )
        guard output.isSuccess else {
            throw CommandError("pod install failed:\n\((output.stdout + output.stderr).suffix(3000))")
        }
    }
}

/// `react-native.config.*` in a clone, which can leave libraries out. The project's own file still counts.
struct NativeConfig {
    private static let names = ["js", "cjs", "mjs", "ts"].map { "react-native.config.\($0)" }
    private let root: URL
    private let own: String?

    init(root: URL) throws {
        self.root = root
        let fm = FileManager.default
        guard let name = Self.names.first(where: { fm.fileExists(atPath: root.appendingPathComponent($0).path) }) else {
            own = nil
            return
        }
        let moved = "appitool-own-\(name)"
        try fm.moveItem(at: root.appendingPathComponent(name), to: root.appendingPathComponent(moved))
        own = moved
    }

    func write(without libraries: [String]) throws {
        let list = String(decoding: try JSONEncoder().encode(libraries.sorted()), as: UTF8.self)
        let text = """
        const file = \(own.map { "require('./\($0)')" } ?? "{}");
        const own = file.default ?? file;
        const dependencies = { ...own.dependencies };
        for (const name of \(list)) {
          dependencies[name] = { ...dependencies[name], platforms: { ...dependencies[name]?.platforms, ios: null } };
        }
        module.exports = { ...own, dependencies };

        """
        try text.write(to: root.appendingPathComponent("react-native.config.cjs"), atomically: true, encoding: .utf8)
    }
}
