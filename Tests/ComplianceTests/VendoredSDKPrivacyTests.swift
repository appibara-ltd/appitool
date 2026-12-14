import Foundation
import Testing
@testable import Compliance

/// The app's own privacy manifest versus the manifests that frameworks committed to the repository
/// ship: a framework's manifest is never taken as the app's, and each framework is read against its own.
@Suite("Privacy manifests of the app and of committed frameworks")
struct VendoredSDKPrivacyTests {
    static let infoPlist = #"<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.example.demo</string></dict></plist>"#

    static func manifest(_ entries: [(String, [String])]) -> Data {
        SyntheticBundle.plistData([
            "NSPrivacyTracking": false,
            "NSPrivacyAccessedAPITypes": entries.map { ["NSPrivacyAccessedAPIType": $0.0, "NSPrivacyAccessedAPITypeReasons": $0.1] },
        ] as [String: Any])
    }

    /// A native app folder with an Info.plist and code reading file dates, optionally with its own
    /// manifest declaring FileTimestamp.
    static func app(ownManifest: Bool) throws -> TemporaryProject {
        let project = try TemporaryProject()
        try project.write("ios/Demo/Info.plist", infoPlist)
        try project.write("ios/Demo/AppDelegate.swift", "let date = url.fileModificationDate")
        if ownManifest {
            try manifest([("NSPrivacyAccessedAPICategoryFileTimestamp", ["C617.1"])])
                .write(to: project.url.appendingPathComponent("ios/Demo/PrivacyInfo.xcprivacy"))
        }
        return project
    }

    /// A framework bundle whose binary calls the given C symbols, with an optional manifest of its own.
    /// `binary` replaces the Mach-O executable with other bytes.
    static func framework(_ project: TemporaryProject, _ path: String, undefined: [String] = [], manifest: Data? = nil, binary: Data? = nil) throws {
        var files: [String: Data] = [:]
        if let manifest { files["PrivacyInfo.xcprivacy"] = manifest }
        let name = (path as NSString).lastPathComponent.replacingOccurrences(of: ".framework", with: "")
        let url = project.url.appendingPathComponent(path)
        try SyntheticBundle.write(SyntheticBundle.Spec(executable: name, files: files, undefined: undefined, signed: false), at: url)
        if let binary { try binary.write(to: url.appendingPathComponent(name)) }
    }

    @Test("a framework's manifest, even a shallower one, is never taken as the app's")
    func layoutSkipsFrameworkManifests() throws {
        let project = try Self.app(ownManifest: true)
        try Self.framework(project, "Foo.framework", manifest: Self.manifest([]))
        try Self.framework(project, "Vendor/Bar.xcframework/ios-arm64/Bar.framework", manifest: Self.manifest([]))
        try project.write("Assets.bundle/PrivacyInfo.xcprivacy", "<plist/>")
        #expect(project.context().layout.privacyManifest == "./ios/Demo/PrivacyInfo.xcprivacy")

        let bare = try Self.app(ownManifest: false)
        try Self.framework(bare, "Foo.framework", manifest: Self.manifest([]))
        try Self.framework(bare, "ios/Pods/Bar.xcframework/ios-arm64/Bar.framework", manifest: Self.manifest([]))
        #expect(bare.context().layout.privacyManifest == "")

        #expect(Layout.isInsideSDKBundle("Vendor/Foo.framework/PrivacyInfo.xcprivacy"))
        #expect(Layout.isInsideSDKBundle("Bar.xcframework/ios-arm64/Bar.framework/PrivacyInfo.xcprivacy"))
        #expect(Layout.isInsideSDKBundle("Pods/Kit/Kit.bundle/PrivacyInfo.xcprivacy"))
        #expect(!Layout.isInsideSDKBundle("ios/Demo/PrivacyInfo.xcprivacy"))
        #expect(!Layout.isInsideSDKBundle("ios/Demo.framework"))
    }

    @Test("the app's own manifest is checked as before when committed frameworks sit next to it")
    func parityWithOwnManifest() throws {
        let project = try Self.app(ownManifest: true)
        try Self.framework(project, "Foo.framework", manifest: Self.manifest([]))
        let findings = PrivacyManifestParity().evaluate(project.context())
        #expect(findings.map(\.severity) == [.pass])
        #expect(findings.first?.message.contains("'FileTimestamp' parity OK") == true)
    }

    @Test("with only framework manifests, the app is reported as having no manifest of its own")
    func parityWithoutOwnManifest() throws {
        let project = try Self.app(ownManifest: false)
        try Self.framework(project, "Foo.framework", manifest: Self.manifest([("NSPrivacyAccessedAPICategoryFileTimestamp", ["C617.1"])]))
        let findings = PrivacyManifestParity().evaluate(project.context())
        #expect(findings.map(\.severity) == [.fail])
        #expect(findings.first?.message.contains("the app has no PrivacyInfo.xcprivacy of its own") == true)
    }

    @Test("no committed frameworks: no finding")
    func noFrameworks() throws {
        let project = try Self.app(ownManifest: true)
        #expect(VendoredSDKPrivacy().evaluate(project.context()).isEmpty)
    }

    @Test("a framework without a manifest, or calling an API its manifest gives no reason for, is a warning")
    func missingAndUndeclared() throws {
        let project = try Self.app(ownManifest: true)
        try Self.framework(project, "Vendor/NoManifest.framework")
        try Self.framework(project, "Vendor/Stat.framework", undefined: ["_stat"], manifest: Self.manifest([("NSPrivacyAccessedAPICategoryUserDefaults", ["CA92.1"])]))
        try Self.framework(project, "Vendor/Good.framework", undefined: ["_stat"], manifest: Self.manifest([("NSPrivacyAccessedAPICategoryFileTimestamp", ["C617.1"])]))
        let findings = VendoredSDKPrivacy().evaluate(project.context())
        let warn = try #require(findings.first)
        #expect(findings.count == 1)
        #expect(warn.severity == .warn)
        #expect(warn.message.contains("2 of 3 committed framework(s)"))
        #expect(warn.file == "Vendor/NoManifest.framework")
        #expect(warn.detail.contains("Vendor/NoManifest.framework: no readable PrivacyInfo.xcprivacy"))
        #expect(warn.detail.contains("Vendor/Stat.framework:NSPrivacyAccessedAPICategoryFileTimestamp: no valid reason in this code bundle manifest"))
        #expect(!warn.detail.contains { $0.hasPrefix("Vendor/Good.framework") })
    }

    @Test("every framework covered by its own manifest: pass")
    func allCovered() throws {
        let project = try Self.app(ownManifest: true)
        try Self.framework(project, "Vendor/Good.framework", undefined: ["_stat", "_mach_absolute_time"], manifest: Self.manifest([
            ("NSPrivacyAccessedAPICategoryFileTimestamp", ["C617.1"]), ("NSPrivacyAccessedAPICategorySystemBootTime", ["35F9.1"]),
        ]))
        let findings = VendoredSDKPrivacy().evaluate(project.context())
        #expect(findings.map(\.severity) == [.pass])
        #expect(findings.first?.message.contains("each of the 1 committed framework(s)") == true)
    }

    @Test("an xcframework is read through its device slice, not the simulator one")
    func xcframeworkDeviceSlice() throws {
        let project = try Self.app(ownManifest: true)
        try Self.framework(project, "Vendor/Kit.xcframework/ios-arm64_x86_64-simulator/Kit.framework", manifest: Self.manifest([]))
        try Self.framework(project, "Vendor/Kit.xcframework/ios-arm64/Kit.framework", undefined: ["_stat"])
        #expect(VendoredSDKPrivacy.frameworks(project.index()).map(\.label) == ["Vendor/Kit.xcframework/ios-arm64/Kit.framework"])
        let warn = try #require(VendoredSDKPrivacy().evaluate(project.context()).first)
        #expect(warn.severity == .warn)
        #expect(warn.detail.contains("Vendor/Kit.xcframework/ios-arm64/Kit.framework: no readable PrivacyInfo.xcprivacy"))
        #expect(warn.detail.contains("Vendor/Kit.xcframework/ios-arm64/Kit.framework:NSPrivacyAccessedAPICategoryFileTimestamp: no valid reason in this code bundle manifest"))
    }

    @Test("a binary that is not Mach-O is skipped, not passed")
    func unreadableBinary() throws {
        let project = try Self.app(ownManifest: true)
        try Self.framework(project, "Vendor/Static.framework", manifest: Self.manifest([]), binary: Data("!<arch>\n".utf8))
        let findings = VendoredSDKPrivacy().evaluate(project.context())
        #expect(findings.map(\.severity) == [.skip])
        #expect(findings.first?.detail == ["Vendor/Static.framework: binary not readable (a static library or not Mach-O), so its Required Reason APIs were not read"])
    }
}
