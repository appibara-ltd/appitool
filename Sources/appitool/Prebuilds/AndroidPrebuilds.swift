import Foundation

/// Compiles React Native's Android libraries in the project itself, and gives the stored files to an app build.
/// rnrepo's Gradle plugin puts them in place of the libraries' source.
struct AndroidPrebuilds {
    let project: ReactNativePrebuilds
    let androidRoot: URL
    let folder: PrebuildFolder

    private static let platform = PrebuildPlatform.android
    static let environmentKey = "APPITOOL_PREBUILDS"

    init(project: ReactNativePrebuilds) throws {
        guard let android = AndroidTasks.findAndroidRoot(in: project.root)?.resolvingSymlinksInPath() else {
            throw CommandError("Android project not found in \(project.root.path).")
        }
        self.project = project
        androidRoot = android
        folder = PrebuildFolder(url: AppitoolPaths.prebuildsDirectory(platform: Self.platform.rawValue))
    }

    /// Name of the app in `usage.json`, the same as its folder in `~/.appitool/android`.
    var app: String {
        AppitoolPaths.projectKey(
            identifier: AndroidTasks.resolvePackageName(in: androidRoot), fallback: project.root.lastPathComponent
        )
    }

    /// What is missing in the project's setup for rnrepo, or `nil` when builds can use prebuilt files.
    var missingSetup: String? {
        guard project.packages.find("@rnrepo/build-tools") != nil else {
            return "the package @rnrepo/build-tools isn't installed"
        }
        let buildFiles = ["build.gradle", "build.gradle.kts"].map { androidRoot.appendingPathComponent($0) }
        guard buildFiles.contains(where: { PackageFiles.code($0).contains("prebuilds-plugin.jar") }) else {
            return "android/build.gradle doesn't load rnrepo's Gradle plugin"
        }
        return nil
    }

    static let setupHint = "Set up rnrepo for Android as its README says: https://www.npmjs.com/package/@rnrepo/build-tools"

    // MARK: - Compile

    /// A library as the Gradle script reads it.
    struct Entry: Codable, Equatable {
        let id: String
        let version: String
        let build: Bool
        /// Name rnrepo's plugin asks for.
        let aar: String
        /// Name of the finished file.
        let zip: String
    }

    /// Whether Gradle has to say which variant of each library the app takes. Otherwise it is the build type.
    static func asksForVariants(_ units: [PrebuildUnit], variant: PrebuildVariant) -> Bool {
        variant.hasOwnBuildType || units.contains { unit in
            unit.skipReason == nil && unit.inputs.contains { $0.label == FingerprintInput.flavor }
        }
    }

    func entries(_ units: [PrebuildUnit], build: Set<String>) -> [Entry] {
        units.filter { $0.skipReason == nil }.map { unit in
            Entry(
                id: unit.id, version: unit.version, build: build.contains(unit.name),
                aar: "\(unit.id)-\(unit.version)-\(classifier(of: unit)).aar", zip: "\(unit.fileName).zip"
            )
        }
    }

    /// Reanimated 4.0 to 4.2 also names the version of worklets.
    private func classifier(of unit: PrebuildUnit) -> String {
        let base = "rn\(project.reactNative.version)"
        let version = unit.version.split(separator: ".").prefix(2).compactMap { Int($0) }
        guard unit.name == "react-native-reanimated", version.count == 2, version[0] == 4, version[1] < 3,
              let worklets = project.packages.find("react-native-worklets")
        else { return base }
        return "\(base)-worklets\(worklets.version)"
    }

    /// Compiles `missing` and returns the finished files by library. A library that fails doesn't stop the others.
    func compile(
        _ missing: [PrebuildUnit], of units: [PrebuildUnit], work: URL, variant: PrebuildVariant, maxWorkers: Int?, silent: Bool
    ) async throws -> (files: [String: URL], output: ProcessRunner.Output) {
        let fm = FileManager.default
        try fm.createDirectory(at: work.appendingPathComponent("zips"), withIntermediateDirectories: true)
        let entries = entries(units, build: Set(missing.map(\.name)))
        try JSONEncoder().encode(entries).write(to: work.appendingPathComponent("libraries.json"))
        let (gradlew, directory) = try GradleTask.locateGradlew(in: androidRoot.path)
        try GradleTask.ensureExecutable(at: gradlew)
        let environment = [
            Self.environmentKey: work.path, "DISABLE_RNREPO": "1",
            "APPITOOL_BUILD_TYPE": variant.configuration, "APPITOOL_VARIANT": variant.gradleName,
        ]
        if Self.asksForVariants(units, variant: variant) {
            let ask = work.appendingPathComponent("variants.gradle")
            try Self.variantsScript.write(to: ask, atomically: true, encoding: .utf8)
            let output = try await ProcessRunner.stream(
                gradlew, arguments: Self.arguments("appitoolVariants", script: ask, maxWorkers: maxWorkers), workingDirectory: directory,
                environment: environment, style: silent ? .silent : .rawStdout
            )
            guard output.isSuccess else { return ([:], output) }
        }
        let script = work.appendingPathComponent("compile.gradle")
        try Self.compileScript.write(to: script, atomically: true, encoding: .utf8)

        let output = try await ProcessRunner.stream(
            gradlew, arguments: Self.arguments("appitoolCompilePrebuilds", script: script, maxWorkers: maxWorkers),
            workingDirectory: directory, environment: environment,
            style: silent ? .silent : .rawStdout
        )
        var files: [String: URL] = [:]
        for unit in missing {
            let file = work.appendingPathComponent("zips/\(unit.fileName).zip")
            if fm.fileExists(atPath: file.path) { files[unit.name] = file }
        }
        return (files, output)
    }

    static func arguments(_ task: String, script: URL, maxWorkers: Int?) -> [String] {
        [task, "--no-daemon", "--build-cache", "--continue", "--no-configuration-cache", "--console=plain"]
            + (maxWorkers.map { ["--max-workers=\($0)"] } ?? []) + ["--init-script", script.path]
    }

    /// Writes which variant of each library the app takes. A task of its own, as Gradle resolves nothing before.
    static let variantsScript = #"""
    // Included builds run this file too.
    if (gradle.parent != null) return

    allprojects { app -> app.plugins.withId('com.android.application') {
      app.tasks.register('appitoolVariants') {
        def name = System.getenv('APPITOOL_VARIANT')
        def classpath = app.configurations.findByName("${name}RuntimeClasspath")
        if (classpath == null) throw new GradleException("The app has no variant '${name}'.")
        def file = new File(System.getenv('APPITOOL_PREBUILDS'), 'variants.json')
        doLast {
          def variants = [:]
          classpath.incoming.resolutionResult.allComponents.each { found ->
            if (!(found.id instanceof org.gradle.api.artifacts.component.ProjectComponentIdentifier)) return
            def variant = found.variants.collect { it.displayName }.find { it.endsWith('RuntimeElements') }
            if (variant) variants[found.id.projectPath] = variant - 'RuntimeElements'
          }
          file.text = groovy.json.JsonOutput.toJson(variants)
        }
      }
    } }
    """#

    /// Publishes the package of each library under the names rnrepo's plugin looks for, and packs it.
    /// Raise `ReactNativePrebuilds.recipeVersion` when a change here changes the result.
    static let compileScript = #"""
    // Included builds run this file too.
    if (gradle.parent != null) return

    def work = new File(System.getenv('APPITOOL_PREBUILDS'))
    def libraries = new groovy.json.JsonSlurper().parse(new File(work, 'libraries.json')).collectEntries { [it.id, it] }
    def buildType = System.getenv('APPITOOL_BUILD_TYPE')
    // By project path, where it isn't the build type.
    def variantsFile = new File(work, 'variants.json')
    def variants = variantsFile.exists() ? new groovy.json.JsonSlurper().parse(variantsFile) : [:]

    // The copies in 'prefab' are only linked against, and most of their size is debug info that no app gets.
    def strip = { project, File aar, File folder ->
      project.ant.unzip(src: aar, dest: folder)
      def binaries = project.fileTree(new File(folder, 'prefab')) { include '**/*.so' }.files
      if (!binaries) return
      def host = new File(project.androidComponents.sdkComponents.ndkDirectory.get().asFile, 'toolchains/llvm/prebuilt')
      def tool = new File(host.listFiles().find { it.directory }, 'bin/llvm-strip')
      binaries.each { file ->
        def process = [tool.path, '--strip-unneeded', file.path].execute()
        def text = new StringBuilder()
        process.waitForProcessOutput(text, text)
        if (process.exitValue() != 0) throw new GradleException("llvm-strip failed for ${file.name}: ${text}")
      }
      aar.delete()
      project.ant.zip(destfile: aar, basedir: folder, defaultexcludes: 'no')
    }

    allprojects { project ->
      def library = libraries[project.name]
      if (!library) return
      def variant = variants[project.path] ?: buildType
      project.plugins.withId('com.android.library') {
        project.apply plugin: 'maven-publish'
        project.androidComponents.finalizeDsl { android ->
          // Some libraries ask for it themselves, and a second time is an error.
          try { android.publishing.singleVariant(variant) {} } catch (ignored) { }
        }
        project.afterEvaluate {
          def component = project.components.findByName(variant)
          if (component == null) return
          project.publishing {
            repositories { maven { name = 'appitool'; url = project.uri(new File(work, 'maven')) } }
            // Also for libraries that aren't compiled now: the others name them as they are prebuilt.
            publications.create('appitoolPrebuild', MavenPublication) {
              from component
              groupId = 'org.rnrepo.public'
              artifactId = library.id
              version = library.version
            }
          }
          // rnrepo's plugin asks for the file by its name, which this metadata would not know.
          project.tasks.withType(GenerateModuleMetadata).configureEach { enabled = false }
          project.tasks.matching { it.name == 'publishAppitoolPrebuildPublicationToAppitoolRepository' }.configureEach {
            doLast {
              def path = "org/rnrepo/public/${library.id}"
              def from = new File(work, "maven/${path}")
              def aar = new File(from, "${library.version}/${library.id}-${library.version}.aar")
              strip(project, aar, new File(work, "aar/${library.id}"))
              def to = new File(work, "pack/${library.id}")
              def target = new File(to, "${path}/${library.version}")
              target.mkdirs()
              project.ant.copy(file: aar, tofile: new File(target, library.aar))
              project.ant.copy(file: new File(from, "${library.version}/${library.id}-${library.version}.pom"), todir: target)
              project.ant.copy(file: new File(from, 'maven-metadata.xml'), todir: target.parentFile)
              def unfinished = new File(work, "zips/${library.zip}.part")
              project.ant.zip(destfile: unfinished, basedir: to)
              unfinished.renameTo(new File(work, "zips/${library.zip}"))
              ['aar', 'pack'].each { new File(work, "${it}/${library.id}").deleteDir() }
            }
          }
        }
      }
    }
    gradle.projectsEvaluated {
      rootProject.tasks.register('appitoolCompilePrebuilds') {
        dependsOn rootProject.subprojects.findAll { libraries[it.name]?.build }.collect {
          it.tasks.matching { task -> task.name == 'publishAppitoolPrebuildPublicationToAppitoolRepository' }
        }
      }
    }
    """#

    // MARK: - Use

    /// What Gradle needs to use the files.
    struct Overlay {
        let flags: [String]
        let environment: [String: String]
        /// File names without extension.
        let files: [String]
        /// Our files.
        let dependencies: [BuildProvenance.PrebuiltFile]
        /// Written by the script: what comes from rnrepo's server.
        let serverFiles: URL
    }

    /// Prepares an app build: our files first, then those of rnrepo's server, and the source of the others.
    /// `restorer` undoes everything after it.
    /// - Parameter server: the libraries rnrepo's server may supply.
    func overlay(_ units: [PrebuildUnit], server: Set<String>, work: URL, restorer: TemporaryFileRestorer) throws -> Overlay {
        let reused = folder.usable(units)
        let files = reused.map(\.fileName)
        let dependencies = try folder.dependencies(files)

        restorer.removeOnRestore(work)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try JSONEncoder().encode(reused.map { folder.zip($0.fileName).path }).write(to: work.appendingPathComponent("files.json"))
        let script = work.appendingPathComponent("use.gradle")
        try Self.useScript.write(to: script, atomically: true, encoding: .utf8)

        // rnrepo looks for all others on its server.
        let others = Set(units.map(\.name)).subtracting(reused.map(\.name)).subtracting(server).sorted()
        if !others.isEmpty {
            let config = try RnrepoConfig(root: project.root)
            let content = try config.leaving(others, toAppOn: Self.platform)
            if config.exists { try restorer.backup(config.url) } else { restorer.removeOnRestore(config.url) }
            try content.write(to: config.url, options: .atomic)
        }
        return Overlay(
            flags: ["--init-script", script.path], environment: [Self.environmentKey: work.path], files: files,
            dependencies: dependencies, serverFiles: work.appendingPathComponent("server.jsonl")
        )
    }

    /// Applies rnrepo's plugin to the app with our files in place. The project's own line for it does nothing more.
    static let useScript = #"""
    // Included builds run this file too.
    if (gradle.parent != null) return

    allprojects { app -> app.plugins.withId('com.facebook.react') {
      if (!app.plugins.hasPlugin('com.android.application')) return
      def work = new File(System.getenv('APPITOOL_PREBUILDS'))
      def repository = new File(work, 'maven')
      app.copy {
        new groovy.json.JsonSlurper().parse(new File(work, 'files.json')).each { from app.zipTree(it) }
        into repository
      }
      def packages = app.fileTree(repository) { include 'org/rnrepo/public/*/*/*.aar' }.files
      def names = packages.collect { it.parentFile.parentFile.name }.unique()
      app.rootProject.allprojects { project ->
        project.repositories {
          if (names) maven {
            url = repository.toURI()
            content { names.each { includeModule('org.rnrepo.public', it) } }
          }
          // Named here, or the plugin makes it the only one for these libraries. It can have the same version of a
          // library, compiled for another React Native.
          maven {
            url = app.uri('https://packages.rnrepo.org/releases')
            content {
              includeGroup('org.rnrepo.public')
              names.each { excludeModule('org.rnrepo.public', it) }
            }
          }
        }
      }

      // The plugin asks rnrepo's server which libraries there are, but takes a library that is in Gradle's cache
      // without asking. So it is shown a folder of that form, with the names of ours, while it starts.
      def home = new File(work, 'home')
      packages.each { file ->
        def folder = new File(home, ".gradle/caches/modules-2/files-2.1/org.rnrepo.public/${file.parentFile.parentFile.name}/${file.parentFile.name}/prebuilt")
        folder.mkdirs()
        new File(folder, file.name).createNewFile()
      }
      // It still asks the server for other variants and revisions of a library in the cache, and would then want those
      // from our folder. So questions about ours fail, which it takes for a no.
      def proxies = ProxySelector.getDefault()
      ProxySelector.setDefault(new ProxySelector() {
        List<Proxy> select(URI uri) {
          if (names.any { uri.path?.contains("/org/rnrepo/public/${it}/") }) throw new IllegalArgumentException('prebuilt by appitool')
          proxies == null ? [Proxy.NO_PROXY] : proxies.select(uri)
        }
        void connectFailed(URI uri, SocketAddress address, IOException error) { proxies?.connectFailed(uri, address, error) }
      })
      def realHome = System.getProperty('user.home')
      System.setProperty('user.home', home.path)
      try {
        app.apply plugin: 'org.rnrepo.tools.prebuilds-plugin'
      } finally {
        System.setProperty('user.home', realHome)
        ProxySelector.setDefault(proxies)
      }

      // The libraries the server had.
      app.afterEvaluate {
        def others = app.configurations.implementation.dependencies.findAll { it.group == 'org.rnrepo.public' && !names.contains(it.name) }
        if (!others) return
        def configuration = app.configurations.detachedConfiguration(others.collect { it.copy() } as org.gradle.api.artifacts.Dependency[])
        configuration.transitive = false
        def list = new File(work, 'server.jsonl')
        configuration.resolvedConfiguration.resolvedArtifacts.each {
          def id = it.moduleVersion.id
          def digest = java.security.MessageDigest.getInstance('SHA-256').digest(it.file.bytes).encodeHex()
          list << groovy.json.JsonOutput.toJson([
            library: id.name, name: it.file.name, sha256: digest.toString(),
            uri: "https://packages.rnrepo.org/releases/org/rnrepo/public/${id.name}/${id.version}/${it.file.name}".toString(),
          ]) + '\n'
        }
      }
    } }
    """#
}
