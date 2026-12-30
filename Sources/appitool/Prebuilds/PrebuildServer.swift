import Foundation
import Rainbow

/// Libraries that an app build takes from rnrepo's server, after those in our folder and before compiling the others.
enum PrebuildServer {
    /// As the Gradle and CocoaPods scripts write it, one line for each file.
    struct File: Codable, Equatable {
        /// Its name in the build tool: the Maven module or the pod.
        let library: String
        let name: String
        let sha256: String
        let uri: String

        var dependency: BuildProvenance.PrebuiltFile { .init(name: name, sha256: sha256, uri: uri) }
    }

    static func read(_ list: URL) -> [File] {
        guard let text = try? String(contentsOf: list, encoding: .utf8) else { return [] }
        var seen: Set<String> = []
        return text.split(separator: "\n").compactMap { try? JSONDecoder().decode(File.self, from: Data($0.utf8)) }
            .filter { seen.insert($0.uri).inserted }.sorted { $0.name < $1.name }
    }

    /// Before the build.
    static func logPlan(_ units: [PrebuildUnit], reused: Int, command: String) {
        let withApp = units.count { $0.skipReason != nil }
        let missing = units.count - withApp - reused
        Log("   Prebuilds:   ".dim + "\(reused) reused, \(missing) missing, \(withApp) with the app".bold)
        guard missing > 0 else { return }
        Log("   💡 Missing libraries come from rnrepo's server if it has them, and are compiled with the app if not.".dim)
        Log("      Prepare your own with '\(command)'.".dim)
    }

    /// When it is known what the server had.
    static func log(_ files: [File]) {
        let libraries = Set(files.map(\.library)).sorted()
        guard !libraries.isEmpty else { return }
        Log("   From rnrepo: ".dim + "\(libraries.count)".bold + " (\(libraries.joined(separator: ", ")))".dim)
    }
}
