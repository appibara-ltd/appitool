import Foundation
@testable import Compliance

/// A throwaway project directory for a test, under the system temporary directory.
/// It is not deleted on deinit: Swift may end an object's lifetime at its last use,
/// which would remove files a test is still reading through a `FileIndex`.
final class TemporaryProject {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("precheck-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    /// Writes a file (creating its directories) and returns its URL.
    @discardableResult
    func write(_ path: String, _ text: String = "") throws -> URL {
        let file = url.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    func directory(_ path: String) throws {
        try FileManager.default.createDirectory(at: url.appendingPathComponent(path), withIntermediateDirectories: true)
    }

    func index(excluding globs: [String] = []) -> FileIndex {
        FileIndex(root: url, excludedGlobs: globs)
    }

    func context(ignore: IgnoreFile = IgnoreFile(), baseline: Baseline? = nil, config: PrecheckConfig = PrecheckConfig()) -> ScanContext {
        let files = index(excluding: ignore.pathGlobs)
        return ScanContext(
            files: files,
            config: config,
            layout: Layout.detect(files: files, config: config),
            framework: FrameworkDetection.detect(files: files),
            suppressor: Suppressor(ignore: ignore, baseline: baseline, files: files)
        )
    }
}

/// Builds partial `.pbxproj` text for tests: only the native target blocks.
enum PBXFixture {
    static func target(_ uuid: String, name: String, productType: String = "com.apple.product-type.application", configurationList: String? = nil) -> String {
        var lines = [
            "\t\t\(uuid) /* \(name) */ = {",
            "\t\t\tisa = PBXNativeTarget;",
        ]
        if let configurationList {
            lines.append("\t\t\tbuildConfigurationList = \(configurationList) /* Build configuration list for PBXNativeTarget \"\(name)\" */;")
        }
        let quotedName = name.contains(" ") ? "\"" + name + "\"" : name
        lines.append("\t\t\tname = \(quotedName);")
        lines.append("\t\t\tproductType = \"\(productType)\";")
        lines.append("\t\t};")
        return lines.joined(separator: "\n") + "\n"
    }
}
