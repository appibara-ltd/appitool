import Foundation

/// Reads a built artifact: picks the app out of a `.app`, `.xcarchive` or `.ipa`, lists its code
/// bundles, and reads plists and the embedded provisioning profile. Nothing in the bundle is executed.
public enum ArtifactBundle {
    /// The app picked out of the artifact.
    public struct Selection: Sendable {
        /// The `.app` to inspect, or nil when none could be picked.
        public let app: URL?
        /// `app`, `xcarchive`, `ipa`, or nil when the path is none of them.
        public let kind: String?
        /// Why no app was picked; empty on success.
        public let gap: String
    }

    // Limits that stop a hostile or corrupt IPA from filling the disk.
    static let maxEntries = 10_000
    static let maxTotalSize: UInt64 = 1024 * 1024 * 1024
    static let maxMemberSize: UInt64 = 512 * 1024 * 1024

    /// An IPA's `Payload/<name>.app/` members are extracted into `scratch`.
    public static func select(_ path: URL?, scratch: URL) -> Selection {
        let fm = FileManager.default
        guard let path else { return Selection(app: nil, kind: nil, gap: "No built artifact was supplied") }
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: path.path, isDirectory: &isDirectory) else {
            return Selection(app: nil, kind: nil, gap: "No built artifact was supplied")
        }
        let suffix = BundlePath.suffix(path.lastPathComponent)
        if isDirectory.boolValue, suffix == ".app" {
            return Selection(app: path, kind: "app", gap: "")
        }
        if isDirectory.boolValue, suffix == ".xcarchive" {
            let applications = path.appendingPathComponent("Products").appendingPathComponent("Applications")
            let names = ((try? fm.contentsOfDirectory(atPath: applications.path)) ?? [])
                .filter { BundlePath.matchesAppGlob($0) }
                .sorted(by: BundlePath.precedes)
            if names.count == 1 {
                return Selection(app: applications.appendingPathComponent(names[0]), kind: "xcarchive", gap: "")
            }
            return Selection(app: nil, kind: "xcarchive", gap: "Archive must contain exactly one .app")
        }
        if !isDirectory.boolValue, suffix == ".ipa" {
            return extractIPA(path, scratch: scratch)
        }
        return Selection(app: nil, kind: nil, gap: "Expected .app, .ipa, or .xcarchive")
    }

    static func extractIPA(_ path: URL, scratch: URL) -> Selection {
        let fm = FileManager.default
        do {
            let archive = try ZipArchive(url: path)
            let entries = archive.entries.filter { isPayloadAppMember($0.name) }
            let apps = Set(entries.map { $0.name.split(separator: "/", omittingEmptySubsequences: false)[1] })
            if apps.count != 1 || entries.isEmpty {
                return Selection(app: nil, kind: "ipa", gap: "IPA must contain exactly one Payload .app")
            }
            // Saturating sum: wrapping could let huge ZIP64 sizes add up to a small total.
            let total = entries.reduce(UInt64(0)) { sum, entry in
                let (next, overflow) = sum.addingReportingOverflow(entry.uncompressedSize)
                return overflow ? UInt64.max : next
            }
            if entries.count > maxEntries || total > maxTotalSize {
                return Selection(app: nil, kind: "ipa", gap: "IPA has too many or too-large members")
            }
            let root = scratch.appendingPathComponent("Payload").appendingPathComponent(String(apps.first!))
            for entry in entries {
                // PurePosixPath(...).parts: empty and "." components drop out.
                let parts = entry.name.split(separator: "/").map(String.init).filter { $0 != "." }
                if parts.contains("..") || entry.uncompressedSize > maxMemberSize {
                    return Selection(app: nil, kind: "ipa", gap: "Unsafe or oversized IPA member")
                }
                let target = parts.reduce(scratch) { $0.appendingPathComponent($1) }
                if entry.isDirectory {
                    try fm.createDirectory(at: target, withIntermediateDirectories: true)
                    continue
                }
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                // A symlink member is written as a regular file holding its target, so nothing points outside the scratch folder.
                let contents = try archive.contents(of: entry)
                try contents.write(to: target)
            }
            return Selection(app: root, kind: "ipa", gap: "")
        } catch {
            return Selection(app: nil, kind: "ipa", gap: "Unreadable IPA")
        }
    }

    /// True when the ZIP member is inside the app bundle: `Payload/<name>.app/...`.
    static func isPayloadAppMember(_ name: String) -> Bool {
        guard name.hasPrefix("Payload/") else { return false }
        let rest = name.dropFirst("Payload/".count)
        guard let slash = rest.firstIndex(of: "/") else { return false }
        let app = rest[..<slash]
        return app.count > ".app".count && app.hasSuffix(".app")
    }

    // MARK: Bundles

    /// The app, then every `.appex`, `.framework` and `.app` directory
    /// below it, in path order (see `BundlePath.precedes`). Values are paths relative to the app ("" for the app).
    public static func codeBundles(_ app: URL) -> [String] {
        var found: [String] = []
        walk(app, relative: "") { relative, isDirectory in
            guard isDirectory else { return }
            let name = relative.split(separator: "/").last.map(String.init) ?? relative
            if [".appex", ".framework", ".app"].contains(BundlePath.suffix(name)) { found.append(relative) }
        }
        return [""] + found.sorted(by: BundlePath.precedes)
    }

    /// The bundle's path relative to the app: "." for the app itself.
    public static func label(_ relative: String) -> String {
        relative.isEmpty ? "." : relative
    }

    static func url(_ app: URL, _ relative: String) -> URL {
        relative.isEmpty ? app : app.appendingPathComponent(relative)
    }

    /// Every file and directory below `directory` (symlinked directories are not entered).
    static func walk(_ directory: URL, relative: String, visit: (String, Bool) -> Void) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names.sorted(by: BundlePath.precedes) {
            let url = directory.appendingPathComponent(name)
            let path = relative.isEmpty ? name : relative + "/" + name
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            let isLink = values?.isSymbolicLink ?? false
            let isDirectory = !isLink && (values?.isDirectory ?? false)
            visit(path, isDirectory)
            if isDirectory { walk(url, relative: path, visit: visit) }
        }
    }

    /// Every regular file (or symlink to one) below `app`, relative, in path order.
    static func files(_ app: URL) -> [String] {
        var found: [String] = []
        walk(app, relative: "") { relative, isDirectory in
            guard !isDirectory else { return }
            var flag: ObjCBool = false
            if FileManager.default.fileExists(atPath: app.appendingPathComponent(relative).path, isDirectory: &flag), !flag.boolValue {
                found.append(relative)
            }
        }
        return found.sorted(by: BundlePath.precedes)
    }

    /// Any parsed property list, or nil.
    public static func plist(_ url: URL) -> Any? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)
    }

    public static func info(_ bundle: URL) -> [String: Any]? {
        plist(bundle.appendingPathComponent("Info.plist")) as? [String: Any]
    }

    /// `CFBundleExecutable` as a plain file name, when that file exists.
    public static func executable(_ bundle: URL, info: [String: Any]) -> URL? {
        guard let name = info["CFBundleExecutable"] as? String, BundlePath.name(name) == name else { return nil }
        let url = name.isEmpty ? bundle : bundle.appendingPathComponent(name)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else { return nil }
        return url
    }

    /// Standalone `.dylib` files directly under `Frameworks/` (excluding `.framework`/`.appex`/`.app` bundles).
    public static func standaloneDylibs(_ app: URL) -> [String] {
        let frameworks = app.appendingPathComponent("Frameworks")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: frameworks.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return []
        }
        var found: [String] = []
        func visit(_ directory: URL, relative: String) {
            let fm = FileManager.default
            guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return }
            for name in names.sorted(by: BundlePath.precedes) {
                let child = directory.appendingPathComponent(name)
                let path = relative + "/" + name
                let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey])
                let isLink = values?.isSymbolicLink ?? false
                let isDir = !isLink && (values?.isDirectory ?? false)
                if isDir {
                    if [".framework", ".appex", ".app"].contains(BundlePath.suffix(name)) { continue }
                    visit(child, relative: path)
                } else if !isLink && (values?.isRegularFile ?? false) && BundlePath.suffix(name) == ".dylib" {
                    found.append(path)
                }
            }
        }
        visit(frameworks, relative: "Frameworks")
        return found.sorted(by: BundlePath.precedes)
    }

    /// The main executable, each nested code bundle's executable, and standalone `.dylib` files under `Frameworks/`.
    public static func machos(_ app: URL, main: URL?) -> [URL] {
        var binaries = main.map { [$0] } ?? []
        for relative in codeBundles(app).dropFirst() {
            let bundle = url(app, relative)
            if let info = info(bundle), let binary = executable(bundle, info: info) {
                binaries.append(binary)
            }
        }
        binaries += standaloneDylibs(app).map { url(app, $0) }
        return binaries
    }

    // MARK: Provisioning profile

    public enum ProfileVerification {
        case missing
        case verified([String: Any])
        case untrusted([String: Any], reason: String)
        case unreadable
    }

    /// Reads `embedded.mobileprovision`, verifies its CMS signature against `anchors`, and decodes the plist payload.
    public static func verifyProfile(_ url: URL, anchors: TrustAnchors = .apple, now: Date = Date()) -> ProfileVerification {
        guard let data = try? Data(contentsOf: url) else { return .missing }
        do {
            let verified = try CMSVerifier.verifyEncapsulated(cms: data, anchors: anchors, now: now)
            guard let plist = (try? PropertyListSerialization.propertyList(from: verified.content, options: [], format: nil)) as? [String: Any] else {
                return .unreadable
            }
            if verified.trust.anchoredToApple {
                return .verified(plist)
            }
            return .untrusted(plist, reason: "Provisioning profile signature does not chain to a trusted Apple root")
        } catch {
            if let plist = profile(url) {
                return .untrusted(plist, reason: "Provisioning profile CMS signature is invalid or unreadable")
            }
            return .unreadable
        }
    }

    /// The property list inside `embedded.mobileprovision` (what `security cms -D` prints). The
    /// CMS envelope keeps the plist as one contiguous octet string, so it is cut out by its
    /// XML markers; the envelope's signature is not checked here.
    public static func profile(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex)
        else { return nil }
        let xml = data.subdata(in: start.lowerBound..<end.upperBound)
        return (try? PropertyListSerialization.propertyList(from: xml, options: [], format: nil)) as? [String: Any]
    }

    /// May a profile entitlement value `allowed` grant the signed `value`?
    public static func permitted(_ value: Any, _ allowed: Any) -> Bool {
        if let value = value as? String, PlistValue.kind(value) == .string,
           let allowed = allowed as? String, PlistValue.kind(allowed) == .string {
            return BundlePath.fnmatch(value, allowed)
        }
        if PlistValue.kind(value) == .array, PlistValue.kind(allowed) == .array,
           let values = value as? [Any], let rules = allowed as? [Any] {
            return values.allSatisfy { item in rules.contains { permitted(item, $0) } }
        }
        // A profile grants list entitlements it leaves open as one wildcard string
        // (associated domains `"*"`, iCloud services `"*"`, container ids `"iCloud.*"`), while the
        // signature lists the values: each value must match the pattern.
        if PlistValue.kind(value) == .array, let values = value as? [Any],
           let pattern = allowed as? String, PlistValue.kind(allowed) == .string {
            return values.allSatisfy { item in
                guard let item = item as? String, PlistValue.kind(item) == .string else { return false }
                return BundlePath.fnmatch(item, pattern)
            }
        }
        return PlistValue.equal(value, allowed)
    }
}

/// Property list values compared by type and value (a `Bool` never equals a number).
enum PlistValue {
    enum Kind: Equatable { case bool, int, real, string, date, data, array, dictionary, other }

    static func kind(_ value: Any) -> Kind {
        if value is String { return .string }
        if value is Date { return .date }
        if value is Data { return .data }
        if value is [String: Any] { return .dictionary }
        if value is [Any] { return .array }
        switch ObjectIdentifier(type(of: value)) {
        case ObjectIdentifier(Bool.self): return .bool
        case ObjectIdentifier(Int.self), ObjectIdentifier(Int64.self), ObjectIdentifier(UInt64.self): return .int
        case ObjectIdentifier(Double.self), ObjectIdentifier(Float.self): return .real
        default: break
        }
        if let number = value as? NSNumber {
            #if canImport(Darwin)
            if CFGetTypeID(number as CFTypeRef) == CFBooleanGetTypeID() { return .bool }
            #endif
            switch String(cString: number.objCType) {
            case "c", "B": return .bool
            case "f", "d": return .real
            default: return .int
            }
        }
        return .other
    }

    static func number(_ value: Any) -> Double? {
        if let integer = value as? Int { return Double(integer) }
        if let real = value as? Double { return real }
        return (value as? NSNumber)?.doubleValue
    }

    /// `type(a) is type(b) and a == b`.
    static func equal(_ a: Any, _ b: Any) -> Bool {
        let lhs = Self.kind(a)
        guard lhs == Self.kind(b) else { return false }
        switch lhs {
        case .string: return (a as? String) == (b as? String)
        case .date: return (a as? Date) == (b as? Date)
        case .data: return (a as? Data) == (b as? Data)
        case .bool: return StaticInputs.truthy(a) == StaticInputs.truthy(b)
        case .int, .real:
            guard let x = number(a), let y = number(b) else { return false }
            return x == y
        case .array:
            guard let x = a as? [Any], let y = b as? [Any], x.count == y.count else { return false }
            return zip(x, y).allSatisfy { equal($0, $1) }
        case .dictionary:
            guard let x = a as? [String: Any], let y = b as? [String: Any], Set(x.keys) == Set(y.keys) else { return false }
            return x.allSatisfy { key, value in y[key].map { equal(value, $0) } ?? false }
        case .other: return false
        }
    }
}

/// Path helpers for bundle contents.
enum BundlePath {
    /// The last dotted part of the final component, "" for `.hidden` or `name.`.
    static func suffix(_ name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        let suffix = String(name[dot...])
        return suffix == "." ? "" : suffix
    }

    /// The final path component, ignoring `.` components.
    static func name(_ path: String) -> String {
        let parts = path.split(separator: "/").filter { $0 != "." }
        return parts.last.map(String.init) ?? ""
    }

    /// Path ordering: component by component, by Unicode code point.
    static func precedes(_ a: String, _ b: String) -> Bool {
        let x = a.split(separator: "/").map { Array($0.unicodeScalars) }
        let y = b.split(separator: "/").map { Array($0.unicodeScalars) }
        for (left, right) in zip(x, y) where left != right {
            return left.lexicographicallyPrecedes(right) { $0.value < $1.value }
        }
        return x.count < y.count
    }

    /// `glob("*.app")`: a name ending in `.app` that does not start with a dot.
    static func matchesAppGlob(_ name: String) -> Bool {
        name.hasSuffix(".app") && !name.hasPrefix(".")
    }

    /// Shell-style name matching where `\\` is an ordinary character (as in entitlement
    /// wildcards such as `group.com.example.*`).
    static func fnmatch(_ name: String, _ pattern: String) -> Bool {
        globMatch(pattern, name, backslashEscapes: false)
    }
}
