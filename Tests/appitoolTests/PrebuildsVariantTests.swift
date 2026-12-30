import Foundation
import Testing
@testable import appitool

@Suite("Prebuilds: configurations and flavors")
struct PrebuildsVariantTests {
    private let app = """
    apply plugin: 'com.android.application'
    android {
        // productFlavors { old { } }
        buildTypes { debug { } release { } preview { initWith release
            matchingFallbacks = ['release'] } }
        flavorDimensions "stage", "store"
        productFlavors {
            staging { dimension "stage" }
            production { dimension "stage" }
            play { dimension "store" }
        }
    }
    """

    private func error(_ body: () throws -> Void) -> String {
        do { try body(); return "" } catch { return error.localizedDescription }
    }

    @Test("Names are found in the project, and unknown ones say which there are")
    func resolve() throws {
        let sample = try SampleProject()
        func ios(_ name: String) throws -> PrebuildVariant { try .resolve(.ios, configuration: name, flavor: nil, root: sample.root) }
        func android(_ name: String, _ flavor: String?) throws -> PrebuildVariant {
            try .resolve(.android, configuration: name, flavor: flavor, root: sample.root)
        }
        #expect(try ios("debug") == PrebuildVariant(configuration: "Debug"))
        #expect(error { _ = try ios("Staging") }.contains("Debug"))
        #expect(try android("Release", "") == PrebuildVariant(configuration: "release"))
        #expect(error { _ = try android("Release", "staging") }.contains("The app has none"))

        try sample.write("android/app/build.gradle", app)
        #expect(try android("Debug", "Staging").gradleName == "stagingDebug")
        #expect(try android("Preview", "productionplay").gradleName == "productionPlayPreview")
        #expect(try android("Debug", "staging").options == " -c debug --flavor staging")
        #expect(try android("Release", nil).options.isEmpty)
        let wrong = error { _ = try android("Debug", "release") }
        #expect(wrong.contains("'release' doesn't exist") && wrong.contains("staging, production, play"))
        #expect(error { _ = try android("Release-Staging", nil) }.contains("debug, release, preview"))

        // Written in a way that can't be read without Gradle.
        try sample.write("android/app/build.gradle", "names.each { n -> productFlavors.create(n) }")
        #expect(try android("Release", "staging").flavor == "staging")
    }

    @Test("Each configuration has files of its own, and only its own settings count")
    func configurations() async throws {
        let sample = try SampleProject()
        func files(_ platform: PrebuildPlatform, _ configuration: String) async throws -> [String] {
            try await sample.units(platform, configuration: configuration).filter { $0.skipReason == nil }.map(\.fileName)
        }
        let release = try await files(.ios, "Release"), debug = try await files(.ios, "Debug")
        #expect(!release.isEmpty && Set(release).isDisjoint(with: debug))
        #expect(Set(try await files(.android, "release")).isDisjoint(with: try await files(.android, "debug")))
        try sample.writeXcodeProject(debugMinimum: "18.0")
        #expect(try await files(.ios, "Release") == release)
        #expect(Set(try await files(.ios, "Debug")).isDisjoint(with: debug))

        let folder = PrebuildFolder(url: sample.root.appendingPathComponent("store"))
        let unit = try #require(try await sample.units(.ios).first { $0.name == "zip" })
        try sample.write("a.zip", "zip")
        try folder.store(sample.root.appendingPathComponent("a.zip"), for: unit)
        let other = try #require(try await sample.units(.ios, configuration: "Debug").first { $0.name == "zip" })
        #expect(folder.status(of: other, records: folder.records()) == .missing(reason: "not compiled for this configuration yet"))
    }

    @Test("A flavor only matters to libraries that have flavors, and to those that need them")
    func flavors() async throws {
        let sample = try SampleProject()
        try sample.write("android/app/build.gradle", app)
        func files(_ flavor: String?) async throws -> [String: String] {
            Dictionary(uniqueKeysWithValues: try await sample.units(.android, configuration: "release", flavor: flavor)
                .map { ($0.name, $0.skipReason ?? $0.fileName) })
        }
        #expect(try await files(nil) == files("staging"))

        try sample.write("node_modules/worklets/android/build.gradle", "android { productFlavors { staging {} } }")
        let none = try await files(nil), staging = try await files("staging"), production = try await files("production")
        #expect(none["worklets"] == "it has flavors, so it needs --flavor")
        #expect(Set(staging.keys.filter { staging[$0] != production[$0] }) == ["worklets", "reanimated", "gestures"])
        #expect(none["zip"] == staging["zip"])

        // What the app says about the variants of its libraries counts for them, too.
        try sample.write("android/app/build.gradle", app + "\nmissingDimensionStrategy 'store', 'play'")
        let after = try await files("staging")
        #expect(after["worklets"] != staging["worklets"] && after["zip"] == staging["zip"])
    }

    @Test("Gradle is only asked for variants when their names aren't clear")
    func asks() {
        let plain = PrebuildUnit(name: "a", version: "1", inputs: [], skipReason: nil)
        let flavored = PrebuildUnit(name: "b", version: "1", inputs: [FingerprintInput(label: FingerprintInput.flavor, digest: "x")], skipReason: nil)
        let debug = PrebuildVariant(configuration: "debug", flavor: "staging")
        #expect(debug.gradleName == "stagingDebug")
        #expect(!AndroidPrebuilds.asksForVariants([plain], variant: debug))
        #expect(AndroidPrebuilds.asksForVariants([plain, flavored], variant: debug))
        #expect(AndroidPrebuilds.asksForVariants([plain], variant: PrebuildVariant(configuration: "preview")))
    }

    @Test("rnrepo leaves Expo's modules to debug apps")
    func expo() {
        let debug = PrebuildRules.skipReason(package: "expo-modules-core", platform: .android, variant: .init(configuration: "debug"))
        let release = PrebuildRules.skipReason(package: "expo-modules-core", platform: .android, variant: .init(configuration: "release"))
        #expect(debug != nil && release == nil)
    }
}
