import Foundation
import Testing
@testable import appitool

@Suite("Prebuilds: flow")
struct PrebuildsFlowTests {
    @Test("Commands: --prebuilds is off by default")
    func options() throws {
        #expect(try FlowIOSCommand.parse([]).prebuilds == false)
        #expect(try FlowIOSCommand.parse(["--prebuilds"]).prebuilds)
        #expect(try FlowAndroidCommand.parse([]).prebuilds == false)
        #expect(try FlowAndroidCommand.parse(["--prebuilds"]).prebuilds)
    }

    @Test("What an iOS flow writes into the project before the build changes no fingerprint")
    func signing() async throws {
        let sample = try SampleProject()
        let ios = sample.root.appendingPathComponent("ios")
        try FileManager.default.removeItem(at: ios.appendingPathComponent("App.xcodeproj"))
        let project = try XcodeFixture.writeProject(
            name: "App", in: ios,
            targets: [.init(name: "App", settings: ["Release": ["PRODUCT_BUNDLE_IDENTIFIER": "com.example.app", "SWIFT_VERSION": "6.0"]])],
            projectSettings: ["Release": ["SDKROOT": "iphoneos"]]
        )
        let file = project.appendingPathComponent("project.pbxproj")
        let original = try Data(contentsOf: file)
        let restorer = TemporaryFileRestorer(enableSignalHandlers: false)
        let changes = try await sample.changes {
            var context = FlowContext(
                platform: .ios, distribution: .appstore, projectDirectory: sample.root, xcodeProjectPath: project.path,
                configuration: "Release", teamId: "TEAM", versionOverride: "9.0", fileRestorer: restorer
            )
            context.version = "9.0"
            context.buildNumber = "1"
            context.installedProfiles = ["com.example.app": .init(name: "Profile", uuid: "uuid-1", path: "/p", bundleId: "com.example.app")]
            try IOSPresetHelpers.prepareSigningAndBuildNumber(context: &context, remoteBuildNumber: "41", sourceLabel: "App Store")
            #expect(try String(contentsOf: file, encoding: .utf8).contains("uuid-1"))
        }
        #expect(changes == ["", ""])
        restorer.restoreAll()
        #expect(try Data(contentsOf: file) == original)
    }

    #if os(macOS) // It runs node, which the Linux image doesn't have.
    @Test("An Android flow uses the stored files, lists them for the provenance, and undoes its changes. A dry run writes nothing")
    func android() async throws {
        let sample = try SampleProject()
        let node = Dictionary(uniqueKeysWithValues: SampleProject.libraries.map { name in
            (name, ["root": sample.root.appendingPathComponent("node_modules/\(name)").path, "platforms": ["android": [:] as [String: String]]] as [String: Any])
        })
        let json = String(decoding: try JSONSerialization.data(withJSONObject: ["dependencies": node]), as: UTF8.self)
        try sample.write("node_modules/react-native/cli.js", "console.log(JSON.stringify(\(json)))")
        try sample.package("@rnrepo/build-tools")
        try sample.write("android/build.gradle", "classpath fileTree(include: ['prebuilds-plugin.jar'])")
        try sample.write("android/gradlew", """
        #!/bin/sh
        printf '%s\\n' "$@" > args.txt
        cat "$APPITOOL_PREBUILDS/files.json" > files.txt
        cat ../rnrepo.config.json > config.txt
        echo '{"library":"screens","name":"screens-1.0.0-rn0.88.1.aar","sha256":"abc","uri":"https://packages.rnrepo.org/s.aar"}' > "$APPITOOL_PREBUILDS/server.jsonl"
        mkdir -p app/build/outputs/bundle/release
        echo aab > app/build/outputs/bundle/release/app-release.aab
        """)
        let config = sample.root.appendingPathComponent(RnrepoConfig.fileName)
        let before = try Data(contentsOf: config)

        try await AppitoolPaths.$testRoot.withValue(sample.root.appendingPathComponent("appitool")) {
            let project = try #require(ReactNativePrebuilds(root: sample.root))
            let units = try await project.units(
                .android, libraries: try await project.libraries(), toolchain: .android(),
                variant: PrebuildVariant(configuration: "release", flavor: nil)
            )
            let unit = try #require(units.first { $0.name == "zip" })
            let zip = sample.root.appendingPathComponent("zip.zip")
            try Data("compiled".utf8).write(to: zip)
            let digest = try BuildProvenance.sha256(of: zip)
            let folder = try AndroidPrebuilds(project: project).folder
            try folder.store(zip, for: unit)

            for dryRun in [true, false] {
                var context = FlowContext(
                    platform: .android, distribution: .appstore, projectDirectory: sample.root, isDryRun: dryRun, bundleId: "com.example.app",
                    prebuilds: true, silent: true, fileRestorer: TemporaryFileRestorer(enableSignalHandlers: false)
                )
                try await AndroidPresetHelpers.build(context: &context, format: .aab)

                let args = try? String(contentsOf: sample.root.appendingPathComponent("android/args.txt"), encoding: .utf8)
                #expect(context.prebuiltFiles == (dryRun ? [] : [
                    .init(name: "\(unit.fileName).zip", sha256: digest),
                    .init(name: "screens-1.0.0-rn0.88.1.aar", sha256: "abc", uri: "https://packages.rnrepo.org/s.aar"),
                ]))
                #expect(context.artifactPaths.count == (dryRun ? 0 : 1))
                #expect(args?.contains("--init-script") == (dryRun ? nil : true))
                #expect(try Data(contentsOf: config) == before)
                #expect(!context.fileRestorer.hasPendingBackups)
                #expect(PrebuildUsage.read(in: folder.url).files.keys.contains(unit.fileName) == !dryRun)
            }
            let files = try String(contentsOf: sample.root.appendingPathComponent("android/files.txt"), encoding: .utf8)
            #expect(files.contains(unit.fileName))
            let denied = try String(contentsOf: sample.root.appendingPathComponent("android/config.txt"), encoding: .utf8)
            #expect(denied.contains("firebase") && !denied.contains("screens") && !denied.contains("\"zip\""))
        }
    }
    #endif
}
