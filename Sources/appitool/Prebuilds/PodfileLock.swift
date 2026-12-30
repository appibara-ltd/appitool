import Foundation

/// The parts of a `Podfile.lock` that say what a pod is compiled with.
struct PodfileLock: Equatable, Sendable {
    struct Pod: Equatable, Sendable {
        var version: String
        /// Parts such as `Pod/Common` count to the pod.
        var needs: Set<String> = []
    }

    private(set) var pods: [String: Pod] = [:]
    /// From a CocoaPods server, so not in `node_modules`.
    private(set) var external: Set<String> = []
    private(set) var checksums: [String: String] = [:]
    /// Folder or podspec on disk by pod, as the Podfile names it.
    private(set) var paths: [String: String] = [:]

    init(_ text: String) {
        var section = ""
        var current: String?
        for line in text.split(whereSeparator: \.isNewline).map(String.init) {
            guard line.hasPrefix(" ") else {
                section = String(line.prefix { $0 != ":" })
                current = nil
                continue
            }
            let indent = line.prefix { $0 == " " }.count
            let content = line.dropFirst(indent).replacingOccurrences(of: "\"", with: "")
            switch section {
            case "PODS":
                guard content.hasPrefix("- ") else { continue }
                let entry = content.dropFirst(2)
                let name = String(entry.prefix { $0 != " " && $0 != "/" && $0 != ":" })
                if indent == 2 {
                    current = name
                    if pods[name] == nil {
                        let version = entry.split(separator: "(").dropFirst().first?.prefix { $0 != ")" }
                        pods[name] = Pod(version: version.map(String.init) ?? "")
                    }
                } else if let current, name != current {
                    pods[current]?.needs.insert(name)
                }
            case "SPEC REPOS":
                if indent == 4, content.hasPrefix("- ") { external.insert(String(content.dropFirst(2))) }
            case "EXTERNAL SOURCES":
                if indent == 2 {
                    current = String(content.prefix { $0 != ":" })
                } else if let current, let path = content.wholeMatch(of: /:(?:path|podspec): (.+)/) {
                    paths[current] = String(path.1)
                }
            case "SPEC CHECKSUMS":
                let parts = content.split(separator: ":", maxSplits: 1)
                if parts.count == 2 { checksums[String(parts[0])] = parts[1].trimmingCharacters(in: .whitespaces) }
            default:
                continue
            }
        }
    }

    /// Pods that come from `folder`. Paths are relative to `ios`, the folder of the Podfile.
    func pods(in folder: URL, ios: URL) -> [String] {
        let folder = folder.resolvingSymlinksInPath().path
        return paths.filter { _, path in
            var source = URL(fileURLWithPath: path, relativeTo: ios).standardizedFileURL
            if source.pathExtension == "podspec" { source.deleteLastPathComponent() }
            return source.resolvingSymlinksInPath().path == folder
        }.keys.sorted()
    }
}
