import Crypto
import Foundation

/// The structural half of `codesign --verify --strict`, done natively so it runs on Linux too:
/// every CodeDirectory's page and special-slot hashes, and the `CodeResources` seal over the
/// bundle's files (with nested code bound by cdhash). Ad-hoc signatures verify.
///
/// Then, like `codesign`, it checks the CMS signature over the CodeDirectory, builds the
/// certificate chain to Apple's roots and evaluates the designated requirement. Revocation needs
/// the network, so it is left to the caller (see `ArtifactReview.review`).
public enum CodeSignatureVerifier {
    public enum Status: String, Sendable {
        /// No code signature present.
        case unsigned = "UNSIGNED"
        case verified = "VERIFIED"
        case invalid = "INVALID"
        /// The signature checks out but the designated requirement could not be fully evaluated,
        /// so it is neither passed nor failed.
        case unavailable = "UNAVAILABLE"
    }

    public struct Result: Sendable {
        public let status: Status
        /// Why the signature did not verify, in `codesign`'s words where it has them.
        public let problems: [String]
        /// The main executable's signature, when it has one.
        public let signature: CodeSignature?
        /// The signer and its chain, for a CMS-signed (not ad-hoc) signature that verified.
        public var trust: SignatureTrust? = nil
        /// Why the result is `unavailable`.
        public var note: String? = nil
    }

    /// Where a bundle keeps its parts.
    struct Layout {
        /// Directory the resource seal is relative to.
        let contentRoot: URL
        let infoPlist: URL
        let executableDirectory: URL
        /// The main executable, relative to `contentRoot`; excluded from the resource seal.
        let executableRelative: String?
        let executable: URL?

        static func of(_ bundle: URL) -> Layout {
            let fm = FileManager.default
            let contents = bundle.appendingPathComponent("Contents")
            let current = bundle.appendingPathComponent("Versions").appendingPathComponent("Current")
            var isDirectory: ObjCBool = false
            let root: URL
            let info: URL
            let executableDirectory: URL
            let executablePrefix: String
            if fm.fileExists(atPath: contents.appendingPathComponent("Info.plist").path) {
                root = contents
                info = contents.appendingPathComponent("Info.plist")
                executableDirectory = contents.appendingPathComponent("MacOS")
                executablePrefix = "MacOS/"
            } else if fm.fileExists(atPath: current.path, isDirectory: &isDirectory), isDirectory.boolValue {
                root = current.resolvingSymlinksInPath()
                info = root.appendingPathComponent("Resources").appendingPathComponent("Info.plist")
                executableDirectory = root
                executablePrefix = ""
            } else {
                root = bundle
                info = bundle.appendingPathComponent("Info.plist")
                executableDirectory = bundle
                executablePrefix = ""
            }
            var executable: URL?
            var relative: String?
            if let plist = ArtifactBundle.plist(info) as? [String: Any],
               let name = plist["CFBundleExecutable"] as? String, !name.isEmpty, BundlePath.name(name) == name {
                let url = executableDirectory.appendingPathComponent(name)
                var flag: ObjCBool = false
                if fm.fileExists(atPath: url.path, isDirectory: &flag), !flag.boolValue {
                    executable = url
                }
                relative = executablePrefix + name
            }
            return Layout(contentRoot: root, infoPlist: info, executableDirectory: executableDirectory,
                          executableRelative: relative, executable: executable)
        }
    }

    /// Verifies a bundle (`.app`, `.appex`, `.framework`). `now` is the validity time for a
    /// signature without a signing time.
    public static func verify(bundle: URL, anchors: TrustAnchors = .apple, now: Date = Date()) -> Result {
        var cache: [String: Result] = [:]
        return verify(bundle: bundle, anchors: anchors, now: now, cache: &cache)
    }

    static func verify(bundle: URL, anchors: TrustAnchors, now: Date, cache: inout [String: Result]) -> Result {
        let key = bundle.standardizedFileURL.path
        if let cached = cache[key] { return cached }

        let layout = Layout.of(bundle)
        guard let executable = layout.executable, let macho = MachO(url: executable) else {
            let result = Result(status: .unsigned, problems: ["code object is not signed at all"], signature: nil)
            cache[key] = result
            return result
        }
        let signed = macho.slices.filter { $0.codeSignature != nil }
        guard !signed.isEmpty else {
            let result = Result(status: .unsigned, problems: ["code object is not signed at all"], signature: nil)
            cache[key] = result
            return result
        }

        var problems: [String] = []
        if signed.count != macho.slices.count {
            problems.append("code object is not signed at all (some architectures)")
        }
        let codeResources = layout.contentRoot.appendingPathComponent("_CodeSignature").appendingPathComponent("CodeResources")
        var main: CodeSignature?
        for slice in signed {
            guard let blob = macho.signatureBlob(slice), let signature = CodeSignature(superblob: blob) else {
                problems.append("invalid signature (code or signature have been modified)")
                continue
            }
            if slice.cpuType == macho.preferred?.cpuType { main = signature }
            problems += verifySlice(macho: macho, slice: slice, signature: signature, layout: layout, codeResources: codeResources)
        }
        if main == nil { main = CodeSignature.read(macho) }
        problems += verifySeal(layout: layout, codeResources: codeResources, signature: main, anchors: anchors, now: now, cache: &cache)
        var trust: SignatureTrust?
        var note: String?
        if problems.isEmpty, let main {
            let outcome = evaluateTrust(main, layout: layout, anchors: anchors, now: now)
            problems += outcome.problems
            trust = outcome.trust
            note = outcome.note
        }
        problems = unique(problems)
        let status: Status = !problems.isEmpty ? .invalid : note != nil ? .unavailable : .verified
        let result = Result(status: status, problems: problems, signature: main, trust: trust, note: note)
        cache[key] = result
        return result
    }

    // MARK: CMS and designated requirement

    static func evaluateTrust(_ signature: CodeSignature, layout: Layout, anchors: TrustAnchors, now: Date)
        -> (problems: [String], trust: SignatureTrust?, note: String?)
    {
        let cdhashes = signature.codeDirectories.map(\.cdhash)
        guard let primaryBlob = signature.blobs[0] ?? signature.codeDirectories.first?.blob,
              let primary = CodeSignature.parseDirectory(primaryBlob)
        else { return (["invalid signature (code or signature have been modified)"], nil, nil) }

        var trust: SignatureTrust?
        if let cms = signature.cms {
            do {
                trust = try CMSVerifier.verify(cms: cms, codeDirectory: primaryBlob, cdhashes: cdhashes, anchors: anchors, now: now)
            } catch {
                return (["invalid signature (code or signature have been modified)"], nil, nil)
            }
        }

        let designated: Requirement?
        do {
            designated = try signature.blobs[UInt32(CodeSignature.slotRequirements)].flatMap { try Requirement.designated(inSet: $0) }
        } catch {
            return ([], trust, "designated requirement could not be read")
        }
        let requirement: Requirement
        if let designated {
            requirement = designated
        } else if trust != nil {
            // Signed without a designated requirement: at least an Apple chain.
            requirement = .anchorAppleGeneric
        } else {
            // Ad-hoc: the implicit requirement is the cdhash itself.
            requirement = .cdhash(primary.cdhash)
        }
        let context = Requirement.Context(
            identifier: primary.identifier,
            cdhashes: cdhashes,
            platform: primary.platform,
            info: ArtifactBundle.plist(layout.infoPlist) as? [String: Any] ?? [:],
            entitlements: signature.entitlements ?? [:],
            trust: trust
        )
        switch requirement.evaluate(context) {
        case .some(true):
            return ([], trust, nil)
        case .some(false):
            return (["does not satisfy its designated Requirement"], trust, nil)
        case .none:
            return ([], trust, "designated requirement could not be fully evaluated")
        }
    }

    // MARK: Executable

    static func verifySlice(macho: MachO, slice: MachO.Slice, signature: CodeSignature, layout: Layout, codeResources: URL) -> [String] {
        var problems: [String] = []
        let reader = ByteReader(macho.data)
        for directory in signature.codeDirectories {
            // Code pages.
            let limit = Int(clamping: directory.codeLimit)
            if limit > slice.size {
                problems.append("invalid signature (code or signature have been modified)")
                continue
            }
            // Real signatures use 4–64 KiB pages (log2 12–16); a shift of 32 or more is malformed
            // (at 64 the page size would be 0 and the division below would trap).
            guard directory.pageSizeLog2 < 32 else {
                problems.append("invalid signature (code or signature have been modified)")
                continue
            }
            let pageSize = directory.pageSizeLog2 == 0 ? max(limit, 1) : 1 << Int(directory.pageSizeLog2)
            let pages = limit == 0 ? 0 : (limit + pageSize - 1) / pageSize
            if pages != directory.codeHashes.count {
                problems.append("invalid signature (code or signature have been modified)")
                continue
            }
            for page in 0..<pages {
                let start = page * pageSize
                let length = min(pageSize, limit - start)
                let bytes = reader.slice(slice.offset + start, length)
                if CodeSignature.digest(bytes, type: directory.hashType).prefix(directory.hashSize) != directory.codeHashes[page] {
                    problems.append("invalid signature (code or signature have been modified)")
                    break
                }
            }

            // Special slots: each bound item must be present and match its hash.
            let infoData = try? Data(contentsOf: layout.infoPlist)
            let resourcesData = try? Data(contentsOf: codeResources)
            let items: [(Int, Data?, String)] = [
                (CodeSignature.slotInfoPlist, infoData, "invalid Info.plist (plist or signature have been modified)"),
                (CodeSignature.slotRequirements, signature.blobs[UInt32(CodeSignature.slotRequirements)], "invalid signature (code or signature have been modified)"),
                (CodeSignature.slotResources, resourcesData, "invalid resource directory (directory or signature have been modified)"),
                (CodeSignature.slotEntitlements, signature.blobs[UInt32(CodeSignature.slotEntitlements)], "invalid entitlements blob (code or signature have been modified)"),
                (CodeSignature.slotDEREntitlements, signature.blobs[UInt32(CodeSignature.slotDEREntitlements)], "invalid entitlements blob (code or signature have been modified)"),
            ]
            for (slot, item, message) in items {
                guard let expected = directory.specialHashes[slot], expected.contains(where: { $0 != 0 }) else { continue }
                guard let item else {
                    problems.append(slot == CodeSignature.slotResources
                        ? "code has no resources but signature indicates they must be present"
                        : message)
                    continue
                }
                if CodeSignature.digest(item, type: directory.hashType).prefix(directory.hashSize) != expected {
                    problems.append(message)
                }
            }
        }
        return problems
    }

    // MARK: Resource seal

    struct Rule {
        let pattern: NSRegularExpression
        let source: String
        let weight: Double
        let omit: Bool
        let optional: Bool
        let nested: Bool
    }

    static func rules(_ value: Any?) -> [Rule] {
        guard let dictionary = value as? [String: Any] else { return [] }
        var rules: [Rule] = []
        for (source, setting) in dictionary {
            guard let pattern = try? NSRegularExpression(pattern: source) else { continue }
            var weight = 1.0, omit = false, optional = false, nested = false
            if let options = setting as? [String: Any] {
                weight = (options["weight"] as? NSNumber)?.doubleValue ?? 1
                omit = StaticInputs.truthy(options["omit"])
                optional = StaticInputs.truthy(options["optional"])
                nested = StaticInputs.truthy(options["nested"])
            } else if !StaticInputs.truthy(setting) {
                // `false` excludes the matched paths from the seal.
                omit = true
            }
            rules.append(Rule(pattern: pattern, source: source, weight: weight, omit: omit, optional: optional, nested: nested))
        }
        // Highest weight first; ties broken by pattern so the choice is stable.
        return rules.sorted { $0.weight != $1.weight ? $0.weight > $1.weight : $0.source < $1.source }
    }

    static func rule(for path: String, in rules: [Rule]) -> Rule? {
        let range = NSRange(location: 0, length: (path as NSString).length)
        return rules.first { $0.pattern.firstMatch(in: path, range: range) != nil }
    }

    static func verifySeal(layout: Layout, codeResources: URL, signature: CodeSignature?, anchors: TrustAnchors, now: Date, cache: inout [String: Result]) -> [String] {
        guard let resources = ArtifactBundle.plist(codeResources) as? [String: Any] else {
            // A bundle with resources but no seal; a seal-less bundle with no files is fine.
            let hasFiles = sealCandidates(layout: layout, rules: [], sealed: [:]).files.contains { !$0.isEmpty }
            if FileManager.default.fileExists(atPath: codeResources.path) {
                return ["invalid resource directory (directory or signature have been modified)"]
            }
            return hasFiles && signature != nil ? ["code has no resources but signature indicates they must be present"] : []
        }
        let modern = resources["files2"] as? [String: Any]
        let sealed = modern ?? (resources["files"] as? [String: Any]) ?? [:]
        let ruleSet = rules(modern != nil ? resources["rules2"] : resources["rules"])

        let candidates = sealCandidates(layout: layout, rules: ruleSet, sealed: sealed)
        var details: [String] = []
        var seen = Set<String>()
        let fm = FileManager.default

        for path in candidates.files {
            let url = layout.contentRoot.appendingPathComponent(path)
            guard let matched = rule(for: path, in: ruleSet), !matched.omit else { continue }
            seen.insert(path)
            guard let entry = sealed[path] else {
                details.append("file added: " + url.path)
                continue
            }
            if let target = (entry as? [String: Any])?["symlink"] as? String {
                if (try? fm.destinationOfSymbolicLink(atPath: url.path)) != target {
                    details.append("file modified: " + url.path)
                }
                continue
            }
            guard let data = try? Data(contentsOf: url) else {
                details.append("file modified: " + url.path)
                continue
            }
            if !matches(entry, data: data) {
                details.append("file modified: " + url.path)
            }
        }

        for (path, bundle) in candidates.nested {
            seen.insert(path)
            guard let entry = sealed[path] as? [String: Any], let expected = entry["cdhash"] as? Data else {
                details.append("file added: " + bundle.path)
                continue
            }
            let nested = CodeSignatureVerifier.verify(bundle: bundle, anchors: anchors, now: now, cache: &cache)
            let hashes = nested.signature?.codeDirectories.map(\.cdhash) ?? []
            if nested.status == .invalid || nested.status == .unsigned || !hashes.contains(expected) {
                details.append("nested code is modified or invalid: " + bundle.path)
            }
        }

        for (path, entry) in sealed where !seen.contains(path) {
            let optional = StaticInputs.truthy((entry as? [String: Any])?["optional"])
                || (rule(for: path, in: ruleSet)?.optional ?? false)
            let omitted = rule(for: path, in: ruleSet)?.omit ?? false
            if !optional, !omitted {
                details.append("file missing: " + layout.contentRoot.appendingPathComponent(path).path)
            }
        }

        guard !details.isEmpty else { return [] }
        return ["a sealed resource is missing or invalid"] + details.sorted()
    }

    /// Files (relative to the content root) and nested code bundles the seal covers.
    static func sealCandidates(layout: Layout, rules: [Rule], sealed: [String: Any]) -> (files: [String], nested: [(String, URL)]) {
        var files: [String] = []
        var nested: [(String, URL)] = []
        func walk(_ directory: URL, _ relative: String) {
            let fm = FileManager.default
            guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return }
            for name in names.sorted() {
                let path = relative.isEmpty ? name : relative + "/" + name
                if relative.isEmpty, name == "_CodeSignature" || name == "CodeResources" { continue }
                if path == layout.executableRelative { continue }
                let url = directory.appendingPathComponent(name)
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                let isLink = values?.isSymbolicLink ?? false
                if !isLink, values?.isDirectory ?? false {
                    // Nested code is sealed whole, by cdhash, when the seal says so.
                    let sealedAsCode = ((sealed[path] as? [String: Any])?["cdhash"]) != nil
                    let nestedRule = rule(for: path, in: rules)?.nested ?? false
                    let sealedFileByFile = sealed.keys.contains { $0.hasPrefix(path + "/") }
                    if sealedAsCode || (nestedRule && !BundlePath.suffix(name).isEmpty && !sealedFileByFile) {
                        nested.append((path, url))
                        continue
                    }
                    walk(url, path)
                } else {
                    files.append(path)
                }
            }
        }
        walk(layout.contentRoot, "")
        return (files, nested)
    }

    /// Does a `files2` (or legacy `files`) entry match the file's bytes?
    static func matches(_ entry: Any, data: Data) -> Bool {
        if let legacy = entry as? Data {
            return Data(Insecure.SHA1.hash(data: data)) == legacy
        }
        guard let entry = entry as? [String: Any] else { return false }
        // Nested code that is a single file (a dylib) is bound by its cdhash.
        if let cdhash = entry["cdhash"] as? Data {
            guard let macho = MachO(data: data) else { return false }
            let hashes = macho.slices.compactMap { slice in
                macho.signatureBlob(slice).flatMap(CodeSignature.init(superblob:))
            }.flatMap { $0.codeDirectories.map(\.cdhash) }
            return hashes.contains(cdhash)
        }
        if let hash2 = entry["hash2"] as? Data {
            return Data(SHA256.hash(data: data)) == hash2
        }
        if let hash = entry["hash"] as? Data {
            return Data(Insecure.SHA1.hash(data: data)) == hash
        }
        return false
    }

    static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }
}
