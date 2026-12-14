import Foundation

/// 5.1.1 SDKs on Apple's list of commonly used third-party SDKs (`commonly-used-sdks.yaml` in the
/// code rules). An app that includes one must ship its privacy manifest and, for a binary
/// dependency, its signature, or App Store Connect rejects the upload (ITMS-91061), so a listed SDK
/// without them fails. Read from the repository:
/// - frameworks committed to it (a `.framework`, or an `.xcframework`, whose signature Xcode keeps in
///   its `_CodeSignature` folder);
/// - committed resource bundles, where a statically linked SDK keeps its manifest;
/// - the pods `Podfile.lock` names: a local pod (`:path`, such as a React Native or Flutter plugin)
///   is read where it is, any other pod in the installed `Pods/` folder. A listed pod that is not
///   installed here is reported as not checked; the built app (`--path`) settles it.
/// Every other SDK is `vendored-sdk-privacy`'s, which only asks for a look.
struct CommonlyUsedSDKPrivacy: PrecheckRule {
    static let id = RuleID.commonlyUsedSDKPrivacy
    static let scope = RuleScope.source

    /// One listed SDK found in the repository.
    struct Unit: Equatable {
        var sdk: String
        var label: String
        var hasManifest: Bool
        /// Nil when no signature applies (source code, or a plain `.framework`).
        var signed: Bool?
    }

    struct Survey: Equatable {
        var units: [Unit] = []
        /// Listed pods `Podfile.lock` names that are not installed here: name and version.
        var unchecked: [String] = []
    }

    static func label(_ path: String) -> String {
        path.hasPrefix("./") ? String(path.dropFirst(2)) : path
    }

    static func survey(_ files: FileIndex, listed: CommonlyUsedSDKs) -> Survey {
        var survey = Survey()
        let fm = FileManager.default
        // Committed resource bundles: which listed SDK each is, and whether one holds its manifest.
        var bundleManifest: [String: Bool] = [:]
        for path in files.find(from: ".", type: .directory, name: "*.bundle") {
            let name = (path as NSString).lastPathComponent
            guard let sdk = listed.owner(ofBundle: name) else { continue }
            bundleManifest[sdk] = (bundleManifest[sdk] ?? false) || CommonlyUsedSDKs.hasManifest(in: files.url(for: path), depth: 2)
        }
        var seen: Set<String> = []
        for path in files.find(from: ".", type: .directory, name: "*.xcframework") where !Layout.isInsideSDKBundle(path) {
            let name = (path as NSString).lastPathComponent
            guard let sdk = listed.listed(name) else { continue }
            let url = files.url(for: path)
            seen.insert(sdk)
            survey.units.append(Unit(sdk: sdk, label: label(path),
                                     hasManifest: CommonlyUsedSDKs.hasManifest(in: url) || bundleManifest[sdk] == true,
                                     signed: isSigned(url)))
        }
        for path in files.find(from: ".", type: .directory, name: "*.framework") where !Layout.isInsideSDKBundle(path) {
            let name = (path as NSString).lastPathComponent
            guard let sdk = listed.listed(name) else { continue }
            seen.insert(sdk)
            survey.units.append(Unit(sdk: sdk, label: label(path),
                                     hasManifest: CommonlyUsedSDKs.hasManifest(in: files.url(for: path)) || bundleManifest[sdk] == true,
                                     signed: nil))
        }
        for (sdk, has) in bundleManifest.sorted(by: { $0.key < $1.key }) where !seen.contains(sdk) {
            seen.insert(sdk)
            survey.units.append(Unit(sdk: sdk, label: "\(sdk) (resource bundle)", hasManifest: has, signed: nil))
        }
        for lock in files.find(from: ".", type: .file, name: "Podfile.lock") {
            let folder = files.url(for: lock).deletingLastPathComponent()
            let parsed = parsePodfileLock(files.text(lock) ?? "")
            let pods = folder.appendingPathComponent("Pods")
            for pod in parsed.pods {
                let local = parsed.paths[pod.name].map { folder.appendingPathComponent($0).standardizedFileURL }
                let podFolder = local ?? pods.appendingPathComponent(pod.name)
                let present = fm.fileExists(atPath: podFolder.path)
                // A pod that is not listed can still hold listed binaries (an SDK repackaged as xcframeworks).
                var binaries: [URL] = []
                if present {
                    binaries = xcframeworks(in: podFolder).filter { listed.listed($0.lastPathComponent) != nil }
                }
                for binary in binaries {
                    guard let sdk = listed.listed(binary.lastPathComponent), !seen.contains(sdk) else { continue }
                    seen.insert(sdk)
                    survey.units.append(Unit(sdk: sdk, label: "\(binary.lastPathComponent) in pod \(pod.name) \(pod.version)",
                                             hasManifest: CommonlyUsedSDKs.hasManifest(in: binary) || CommonlyUsedSDKs.hasManifest(in: podFolder, depth: 8),
                                             signed: isSigned(binary)))
                }
                guard let sdk = listed.listed(pod.name), !seen.contains(sdk) else { continue }
                seen.insert(sdk)
                if present {
                    survey.units.append(Unit(sdk: sdk, label: "pod \(pod.name) \(pod.version)",
                                             hasManifest: CommonlyUsedSDKs.hasManifest(in: podFolder, depth: 8), signed: nil))
                } else {
                    survey.unchecked.append("\(pod.name) \(pod.version)")
                }
            }
        }
        return survey
    }

    /// Xcode keeps an `.xcframework`'s signature in its `_CodeSignature` folder.
    static func isSigned(_ xcframework: URL) -> Bool {
        FileManager.default.fileExists(atPath: xcframework.appendingPathComponent("_CodeSignature").path)
    }

    /// The `.xcframework` folders at most four folders below `folder`.
    static func xcframeworks(in folder: URL) -> [URL] {
        let fm = FileManager.default
        var out: [URL] = []
        var stack: [(URL, Int)] = [(folder, 0)]
        while let (current, level) = stack.popLast() {
            guard let names = try? fm.contentsOfDirectory(atPath: current.path) else { continue }
            for name in names.sorted() where !name.hasPrefix(".") && name != "node_modules" {
                let url = current.appendingPathComponent(name)
                var isDirectory: ObjCBool = false
                guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue,
                      (try? fm.destinationOfSymbolicLink(atPath: url.path)) == nil else { continue }
                if name.hasSuffix(".xcframework") {
                    out.append(url)
                } else if level < 4 {
                    stack.append((url, level + 1))
                }
            }
        }
        return out.sorted { $0.path < $1.path }
    }

    /// The pods of a `Podfile.lock` (`PODS:`, top-level names without subspecs, with their version)
    /// and the local path of each `:path` pod (`EXTERNAL SOURCES:`).
    static func parsePodfileLock(_ text: String) -> (pods: [(name: String, version: String)], paths: [String: String]) {
        var pods: [(name: String, version: String)] = []
        var paths: [String: String] = [:]
        var section = ""
        var external: String?
        var seen: Set<String> = []
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if !raw.hasPrefix(" "), raw.hasSuffix(":") {
                section = String(raw.dropLast())
                continue
            }
            if section == "PODS", raw.hasPrefix("  - ") {
                // "  - FirebaseCore (10.20.0):" or "  - Firebase/Core (10.20.0)"
                let entry = raw.dropFirst(4).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                guard let open = entry.firstIndex(of: "(") else { continue }
                let name = String(entry[..<open]).trimmingCharacters(in: .whitespaces)
                let pod = String(name.split(separator: "/").first ?? Substring(name))
                let version = String(entry[entry.index(after: open)...].prefix { $0 != ")" })
                if seen.insert(pod).inserted { pods.append((pod, version)) }
            } else if section == "EXTERNAL SOURCES" {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if raw.hasPrefix("  "), !raw.hasPrefix("    "), line.hasSuffix(":") {
                    external = String(line.dropLast()).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                } else if let pod = external, line.hasPrefix(":path:") {
                    let value = line.dropFirst(":path:".count).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                    paths[pod] = value
                }
            }
        }
        return (pods, paths)
    }

    func evaluate(_ context: ScanContext) -> [Finding] {
        let listed = context.commonlyUsedSDKs
        guard !listed.isEmpty else { return [] }
        let survey = Self.survey(context.files, listed: listed)
        guard !survey.units.isEmpty || !survey.unchecked.isEmpty else { return [] }
        var out = output(context)
        var failing: [String] = []
        for unit in survey.units {
            if !unit.hasManifest { failing.append("\(unit.label): ships no privacy manifest") }
            if unit.signed == false { failing.append("\(unit.label): not signed (no _CodeSignature folder)") }
        }
        let unchecked = survey.unchecked.isEmpty ? [] : ["Not installed here, so not checked (run pod install, or pass the built app with --path): " + survey.unchecked.joined(separator: ", ")]
        let names = Array(Set(survey.units.map(\.sdk))).sorted()
        if !failing.isEmpty {
            out.fail("5.1.1 Commonly used SDKs — \(failing.count) problem(s) with SDKs on Apple's list of commonly used SDKs: each must ship its privacy manifest, and a binary one its signature, or App Store Connect rejects the upload (ITMS-91061)")
            out.detail((failing + unchecked).joined(separator: "\n"))
        } else if !names.isEmpty {
            out.pass("5.1.1 Commonly used SDKs — every SDK on Apple's list found here ships its privacy manifest (\(names.joined(separator: ", ")))")
            if !unchecked.isEmpty { out.detail(unchecked.joined(separator: "\n")) }
        } else {
            out.skip("5.1.1 Commonly used SDKs — not checked: the SDKs on Apple's list that CocoaPods installs are not installed here (\(survey.unchecked.joined(separator: ", "))); run pod install, or pass the built app with --path")
        }
        return out.findings
    }
}
