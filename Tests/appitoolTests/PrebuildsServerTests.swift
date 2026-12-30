import Foundation
import Testing
@testable import appitool

@Suite("Prebuilds: rnrepo's server")
struct PrebuildsServerTests {
    private func candidates(_ sample: SampleProject, _ platform: PrebuildPlatform = .android) async throws -> [String] {
        let units = try await sample.units(platform)
        return try #require(ReactNativePrebuilds(root: sample.root)).serverCandidates(units).sorted()
    }

    @Test("Libraries with a patch, and those compiled with one, come from their source")
    func patched() async throws {
        let sample = try SampleProject()
        // Firebase is on the denyList.
        #expect(try await candidates(sample) == ["gestures", "reanimated", "screens", "worklets", "zip"])
        try sample.write("patches/zip+1.0.0.patch", "")
        #expect(try await candidates(sample) == ["gestures", "reanimated", "screens", "worklets"])
        try sample.write("patches/worklets+1.0.0.patch", "")
        #expect(try await candidates(sample) == ["screens"])
        #expect(try await candidates(sample, .ios) == ["screens"])
    }

    @Test("Patches named in the project's settings count", arguments: [
        ("package.json", #"{"name":"app","patchedDependencies":{"zip@1.0.0":"fixes/z.patch"}}"#),
        ("package.json", #"{"name":"app","pnpm":{"patchedDependencies":{"zip":"fixes/z.patch"}}}"#),
        ("package.json", #"{"name":"app","resolutions":{"zip@npm:1.0.0":"patch:zip@npm%3A1.0.0#~/fixes/z.patch"}}"#),
        ("pnpm-workspace.yaml", "packages:\n  - screens\npatchedDependencies:\n  'zip@1.0.0': fixes/z.patch\nother:\n  gestures: x\n"),
    ])
    func settings(file: String, text: String) async throws {
        let sample = try SampleProject()
        try sample.write(file, text)
        let found = try await candidates(sample)
        #expect(!found.contains("zip") && found.contains("screens") && found.contains("gestures"))
    }

    @Test("File names of each package manager", arguments: [
        "@s+lib+1.0.0.patch", "@s+lib+1.0.0+001+first.patch", "other++@s+lib+1.0.0.patch", "@s%2Flib@1.0.0.patch", "@s__lib@1.0.0.patch",
        "@s-lib-npm-1.0.0-abc123.patch", "@s/lib+1.0.0.patch", "@s/lib",
    ])
    func names(patch: String) {
        #expect(ReactNativePrebuilds.isPatch(patch, of: "@s/lib"))
        for other in ["@s/li", "@s/lib-extra", "lib", "s"] { #expect(!ReactNativePrebuilds.isPatch(patch, of: other), "\(other)") }
    }

    @Test("What the build tools wrote is read once for each file, and unfinished lines don't count")
    func list() throws {
        let sample = try SampleProject()
        let line = #"{"library":"RNScreens","name":"s.zip","sha256":"a","uri":"https://x/s.zip"}"#
        try sample.write("list", "\(line)\n\(line)\n{\"library\":")
        let files = PrebuildServer.read(sample.root.appendingPathComponent("list"))
        #expect(files.map(\.dependency) == [.init(name: "s.zip", sha256: "a", uri: "https://x/s.zip")])
        #expect(PrebuildServer.read(sample.root.appendingPathComponent("missing")).isEmpty)
    }
}
