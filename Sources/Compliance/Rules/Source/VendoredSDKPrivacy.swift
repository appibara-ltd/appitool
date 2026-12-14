import Foundation

/// 5.1.1 the frameworks committed to the repository (a vendored `.framework`, or the device slice of
/// an `.xcframework`), each against its own privacy manifest: the same reading the built-app
/// checks give every embedded framework (`artifact-embedded-sdk`, `artifact-reason-api`), done
/// before there is a build. A framework's manifest covers only that framework, never the app.
struct VendoredSDKPrivacy: PrecheckRule {
    static let id = RuleID.vendoredSDKPrivacy
    static let scope = RuleScope.source

    /// One framework bundle to read, with the path the report names it by.
    struct Framework: Equatable {
        var label: String
        var url: URL
    }

    /// The vendored frameworks under the scanned folders, in path order. For an `.xcframework`, the
    /// first device slice's framework (a simulator slice only when it has no device one); an
    /// `.xcframework` of static libraries holds no framework bundle and is left out. A `.framework`
    /// inside another framework or an `.xcframework` is read only as that slice.
    static func frameworks(_ files: FileIndex) -> [Framework] {
        var out: [Framework] = []
        for path in files.find(from: ".", type: .directory, name: "*.xcframework") where !Layout.isInsideSDKBundle(path) {
            guard let slice = deviceSlice(files.url(for: path)) else { continue }
            out.append(Framework(label: label(path) + "/" + slice.relative, url: slice.url))
        }
        for path in files.find(from: ".", type: .directory, name: "*.framework") where !Layout.isInsideSDKBundle(path) {
            out.append(Framework(label: label(path), url: files.url(for: path)))
        }
        return out.sorted { $0.label.utf8.lexicographicallyPrecedes($1.label.utf8) }
    }

    static func label(_ path: String) -> String {
        path.hasPrefix("./") ? String(path.dropFirst(2)) : path
    }

    /// The `.framework` of an `.xcframework`'s first device slice (`ios-arm64`, not `…-simulator` or
    /// `…-maccatalyst`), else of its first slice.
    static func deviceSlice(_ xcframework: URL) -> (relative: String, url: URL)? {
        let fm = FileManager.default
        guard let slices = try? fm.contentsOfDirectory(atPath: xcframework.path) else { return nil }
        let ordered = slices.filter { !$0.hasPrefix(".") && !$0.hasPrefix("_") }.sorted()
        let device = ordered.filter { $0.hasPrefix("ios-") && !$0.contains("simulator") && !$0.contains("maccatalyst") }
        for slice in device + ordered.filter({ !device.contains($0) }) {
            let folder = xcframework.appendingPathComponent(slice)
            guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { continue }
            if let name = names.sorted().first(where: { $0.hasSuffix(".framework") }) {
                return (slice + "/" + name, folder.appendingPathComponent(name))
            }
        }
        return nil
    }

    /// Whether a committed resource bundle named for the framework (`Foo.bundle`, `Foo_Privacy.bundle`)
    /// holds a privacy manifest: where a statically linked SDK keeps it.
    static func bundleManifest(for framework: String, bundles: [(name: String, url: URL)]) -> Bool {
        let own = CommonlyUsedSDKs([(framework as NSString).deletingPathExtension])
        return bundles.contains { own.owner(ofBundle: $0.name) != nil && CommonlyUsedSDKs.hasManifest(in: $0.url, depth: 2) }
    }

    func evaluate(_ context: ScanContext) -> [Finding] {
        // An SDK on Apple's commonly used list is commonly-used-sdk-privacy's, which fails it.
        let listed = context.commonlyUsedSDKs
        let frameworks = Self.frameworks(context.files).filter { listed.listed($0.url.lastPathComponent) == nil }
        let bundles = context.files.find(from: ".", type: .directory, name: "*.bundle").map { (($0 as NSString).lastPathComponent, context.files.url(for: $0)) }
        guard !frameworks.isEmpty else { return [] }
        var out = output(context)
        var issues: [String] = []
        var unavailable: [String] = []
        var needLook: Set<String> = []
        for framework in frameworks {
            let manifest = framework.url.appendingPathComponent("PrivacyInfo.xcprivacy")
            if ArtifactBundle.plist(manifest) == nil, !Self.bundleManifest(for: framework.url.lastPathComponent, bundles: bundles) {
                issues.append(framework.label + ": no readable PrivacyInfo.xcprivacy")
                needLook.insert(framework.label)
            }
            let reasons = ArtifactReview.bundleReasons(framework.url, label: framework.label)
            // The line above already names a manifest that cannot be read.
            let own = reasons.issues.filter { !$0.hasSuffix(": unreadable privacy manifest") }
            if !own.isEmpty { needLook.insert(framework.label) }
            issues += own
            unavailable += reasons.unavailable.map { $0.replacingOccurrences(of: ": nm unavailable", with: ": binary not readable (a static library or not Mach-O), so its Required Reason APIs were not read") }
        }
        let count = frameworks.count
        if !issues.isEmpty {
            out.warn("5.1.1 Vendored SDK privacy — \(needLook.count) of \(count) committed framework(s) lack a privacy manifest or call Required Reason APIs their own manifest gives no reason for; each SDK must ship its own PrivacyInfo.xcprivacy", file: frameworks.first { needLook.contains($0.label) }?.label)
            out.detail((issues + unavailable).joined(separator: "\n"))
        } else if !unavailable.isEmpty {
            out.skip("5.1.1 Vendored SDK privacy — every committed framework has a privacy manifest, but some binaries could not be read, so their Required Reason APIs were not compared with it")
            out.detail(unavailable.joined(separator: "\n"))
        } else {
            out.pass("5.1.1 Vendored SDK privacy — each of the \(count) committed framework(s) has a privacy manifest that covers the Required Reason APIs it calls")
        }
        return out.findings
    }
}
