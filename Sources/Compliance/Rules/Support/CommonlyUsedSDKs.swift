import Foundation

/// Apple's list of commonly used third-party SDKs, as the code rules' `commonly-used-sdks.yaml`
/// gives it. An app that includes one of them must ship that SDK's privacy manifest, and, when the
/// SDK is a binary dependency, its signature; App Store Connect rejects the upload otherwise
/// (ITMS-91061). Names are compared without regard to case, and "-" and "_" count as the same.
public struct CommonlyUsedSDKs: Sendable, Equatable {
    public let names: [String]
    let keys: [String: String]

    public init(_ names: [String] = []) {
        self.names = names
        var keys: [String: String] = [:]
        for name in names { keys[Self.key(name)] = keys[Self.key(name)] ?? name }
        self.keys = keys
    }

    public var isEmpty: Bool { names.isEmpty }

    static func key(_ name: String) -> String {
        name.lowercased().replacingOccurrences(of: "-", with: "_")
    }

    /// The listed name `name` (a framework, pod or package name, with or without its extension) is.
    public func listed(_ name: String) -> String? {
        var base = name
        for suffix in [".xcframework", ".framework", ".bundle"] where base.hasSuffix(suffix) { base.removeLast(suffix.count) }
        return keys[Self.key(base)]
    }

    /// The listed SDK a resource bundle belongs to, by its name: `SDWebImage.bundle` (CocoaPods),
    /// `FirebaseCore_Privacy.bundle`, `Alamofire_Alamofire.bundle` (Swift packages name it
    /// `<package>_<target>`).
    public func owner(ofBundle name: String) -> String? {
        var base = name
        if base.hasSuffix(".bundle") { base.removeLast(".bundle".count) }
        if let whole = listed(base) { return whole }
        for part in base.split(separator: "_").map(String.init) {
            var trimmed = part
            for suffix in ["Privacy", "Resources", "Resource"] where trimmed.hasSuffix(suffix) && trimmed.count > suffix.count {
                trimmed.removeLast(suffix.count)
            }
            if let found = listed(part) ?? listed(trimmed) { return found }
        }
        return nil
    }

    /// Whether a readable PrivacyInfo.xcprivacy is at most `depth` folders below `folder`.
    public static func hasManifest(in folder: URL, depth: Int = 6) -> Bool {
        manifests(in: folder, depth: depth).first != nil
    }

    /// The readable PrivacyInfo.xcprivacy files at most `depth` folders below `folder`.
    public static func manifests(in folder: URL, depth: Int = 6) -> [URL] {
        let fm = FileManager.default
        var out: [URL] = []
        var stack: [(URL, Int)] = [(folder, 0)]
        while let (current, level) = stack.popLast() {
            guard let names = try? fm.contentsOfDirectory(atPath: current.path) else { continue }
            for name in names.sorted() {
                let url = current.appendingPathComponent(name)
                var isDirectory: ObjCBool = false
                guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
                if isDirectory.boolValue {
                    if level < depth, (try? fm.destinationOfSymbolicLink(atPath: url.path)) == nil { stack.append((url, level + 1)) }
                } else if name == "PrivacyInfo.xcprivacy", ArtifactBundle.plist(url) != nil {
                    out.append(url)
                }
            }
        }
        return out
    }
}
