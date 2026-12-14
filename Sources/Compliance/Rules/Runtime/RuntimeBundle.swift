import Foundation

extension RuntimeReview {
    /// Keys Xcode adds or rewrites when it builds, so a bundle that has them and a project that
    /// doesn't is not drift. Matched as prefixes.
    static let buildAddedKeys = [
        "DT", "BuildMachine", "CFBundleSupportedPlatforms", "MinimumOSVersion", "UIDeviceFamily",
        "CFBundleInfoDictionaryVersion", "CFBundleNumericVersion", "LSRequiresIPhoneOS",
        "UIRequiredDeviceCapabilities", "CFBundleDevelopmentRegion", "CFBundlePackageType",
        "CFBundleShortVersionString", "CFBundleVersion", "CFBundleName", "CFBundleDisplayName",
        "CFBundleExecutable", "CFBundleIdentifier", "UILaunchScreen", "UISupportedInterfaceOrientations",
    ]

    /// The shipped-bundle records for a simulator `.app`, read without running anything: its
    /// purpose strings and how its Info.plist differs from the project's (`dyn-shipped-bundle`),
    /// the Xcode that built it (`dyn-shipped-sdk`), and the frameworks it links (`dyn-shipped-links`).
    /// - Parameter project: the project's Info.plist values (with its `INFOPLIST_KEY_*` settings), or nil.
    public static func bundleRecords(
        app: URL, project: [String: Any]?, requirements: SDKRequirements = .builtIn, now: Date = Date()
    ) -> [Record] {
        guard let info = ArtifactBundle.info(app) else {
            return [
                Record(.skip, "5.1.1", "dyn-shipped-bundle", "the app has no readable Info.plist"),
                Record(.skip, "2.1", "dyn-shipped-sdk", "the app has no readable Info.plist"),
                Record(.skip, "2.5.1", "dyn-shipped-links", "the app has no readable Info.plist"),
            ]
        }
        return plistRecords(installed: info, project: project) + [sdkRecord(info, requirements: requirements, now: now), linksRecord(app: app, info: info)]
    }

    /// One record per purpose string the bundle declares, one FINDING per purpose string only the
    /// project declares, and a summary of the keys that differ.
    public static func plistRecords(installed: [String: Any], project: [String: Any]?) -> [Record] {
        func isPurposeString(_ key: String) -> Bool { key.hasPrefix("NS") && key.hasSuffix("UsageDescription") }
        func guideline(_ key: String) -> String { key == "NSUserTrackingUsageDescription" ? "5.1.2" : "5.1.1" }
        var records: [Record] = []
        let installedKeys = installed.keys.sorted()
        for key in installedKeys where isPurposeString(key) {
            let value = installed[key] as? String ?? ""
            if value.isEmpty {
                records.append(Record(.finding, guideline(key), "dyn-shipped-bundle:\(key)", "the app's Info.plist has \(key) but it is EMPTY (the validator treats an empty purpose string as missing)"))
            } else {
                records.append(Record(.pass, guideline(key), "dyn-shipped-bundle:\(key)", "the app's Info.plist declares \(key) (\"\(String(value.prefix(80)))\")"))
            }
        }
        guard let project else {
            records.append(Record(.pass, "5.1.1", "dyn-shipped-bundle", "the app's Info.plist has \(installedKeys.count) keys (no project Info.plist to compare against)"))
            return records
        }
        let projectKeys = Set(project.keys)
        let onlyProject = projectKeys.subtracting(installed.keys).sorted()
        let onlyBundle = Set(installed.keys).subtracting(projectKeys)
            .filter { key in !buildAddedKeys.contains { key.hasPrefix($0) } }
            .sorted()
        for key in onlyProject where isPurposeString(key) {
            records.append(Record(.finding, guideline(key), "dyn-shipped-bundle:\(key)", "\(key) is in the project's Info.plist but NOT in the built app (a build setting or target-specific plist dropped it)"))
        }
        var summary = "the app's Info.plist has \(installedKeys.count) keys; \(onlyProject.count + onlyBundle.count) key(s) differ from the project's Info.plist"
        if !onlyProject.isEmpty { summary += " (only in the project: \(onlyProject.joined(separator: " ")))" }
        if !onlyBundle.isEmpty { summary += " (only in the app: \(onlyBundle.joined(separator: " ")))" }
        records.append(Record(.pass, "5.1.1", "dyn-shipped-bundle", summary))
        return records
    }

    /// The SDK the app was built with (`DTSDKName`, else `DTXcode` 2620 as Xcode 26) against the SDK
    /// App Store Connect requires on `now` and from an announced date (`SDKRequirements`).
    public static func sdkRecord(_ info: [String: Any], requirements: SDKRequirements = .builtIn, now: Date = Date()) -> Record {
        let xcode = info["DTXcode"] as? String ?? ""
        let sdk = info["DTSDKName"] as? String ?? ""
        let xcodeBuild = info["DTXcodeBuild"] as? String ?? ""
        guard !xcode.isEmpty, xcode.allSatisfy({ $0.isASCII && $0.isNumber }), let version = Int(xcode) else {
            return Record(.skip, "2.1", "dyn-shipped-sdk", "the app's Info.plist carries no DTXcode; the build toolchain cannot be read from this bundle")
        }
        let sdkText = sdk.isEmpty ? "" : " DTSDKName=\(sdk)"
        let buildText = xcodeBuild.isEmpty ? "" : " DTXcodeBuild=\(xcodeBuild)"
        let sdkVersion = sdk.range(of: "[0-9]+(\\.[0-9]+)*$", options: .regularExpression).map { String(sdk[$0]) }
        let major = sdkVersion.flatMap { $0.split(separator: ".").first.flatMap { Int($0) } } ?? version / 100
        let built = sdkVersion.map { "iOS \($0) SDK" } ?? "Xcode \(version / 100) toolchain"
        let verdict = requirements.judge(sdk: major, at: now)
        let text = "the app's Info.plist: DTXcode=\(xcode)\(buildText)\(sdkText) (\(SDKRequirements.sentence(verdict, built: built)))"
        if case .meets = verdict { return Record(.pass, "2.1", "dyn-shipped-sdk", text) }
        return Record(.finding, "2.1", "dyn-shipped-sdk", text)
    }

    /// The executable's linked libraries. Xcode's Debug builds keep the code in
    /// `<executable>.debug.dylib`, so that is read too when it is there.
    public static func linksRecord(app: URL, info: [String: Any]) -> Record {
        guard let executable = ArtifactBundle.executable(app, info: info) else {
            return Record(.skip, "2.5.1", "dyn-shipped-links", "the executable was not found in the app")
        }
        guard let main = MachO(url: executable) else {
            return Record(.skip, "2.5.1", "dyn-shipped-links", "the executable could not be read as a Mach-O file")
        }
        var lines = main.otoolLines
        var read = executable.lastPathComponent
        let debug = app.appendingPathComponent(executable.lastPathComponent + ".debug.dylib")
        if let dylib = MachO(url: debug) {
            lines += dylib.otoolLines
            read += " + \(debug.lastPathComponent) (Debug build: the code lives in the dylib)"
        }
        let privateLinks = Array(Set(lines.filter { $0.contains("PrivateFrameworks/") }.map(linkedPath))).sorted().prefix(3)
        if !privateLinks.isEmpty {
            return Record(.finding, "2.5.1", "dyn-shipped-links", "\(read) links a private framework: \(privateLinks.joined(separator: " "))")
        }
        return Record(.pass, "2.5.1", "dyn-shipped-links", "\(read): \(lines.count) linked libraries, none under /System/Library/PrivateFrameworks (linkage only; private selectors are not visible here)")
    }

    /// The path of an `otool -L` line, without its version suffix.
    static func linkedPath(_ line: String) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let range = trimmed.range(of: " (") else { return trimmed }
        return String(trimmed[..<range.lowerBound])
    }

    /// `release` or `debug` from the app's parent folder (`Release-iphonesimulator`), else `unknown`.
    /// A property list can't tell the configurations apart, so it is never read for this.
    public static func buildConfig(app: URL) -> String {
        switch app.deletingLastPathComponent().lastPathComponent {
        case "Debug-iphonesimulator": return "debug"
        case "Release-iphonesimulator": return "release"
        default: return "unknown"
        }
    }

    /// Whether `UIDeviceFamily` lists the iPad (2).
    public static func supportsIPad(_ info: [String: Any]) -> Bool {
        let family = info["UIDeviceFamily"] as? [Any] ?? []
        return family.contains { ($0 as? Int) == 2 || ($0 as? NSNumber)?.intValue == 2 }
    }
}
