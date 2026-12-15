import Foundation
import Testing
@testable import Compliance

@Suite("Fonts: names inside the file and fonts Apple designs")
struct AppleFontTests {
    static let beforeRejection = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15
    static let afterRejection = Date(timeIntervalSince1970: 1_830_000_000)    // 2027-12-28

    static func context(_ project: TemporaryProject, now: Date = beforeRejection) -> ScanContext {
        let files = project.index()
        return ScanContext(files: files, config: PrecheckConfig(), layout: Layout.detect(files: files, config: PrecheckConfig()),
                           framework: FrameworkDetection.detect(files: files), suppressor: Suppressor(ignore: IgnoreFile(), baseline: nil, files: files),
                           now: now)
    }

    // MARK: Reader

    @Test("reads family, style, full name, PostScript name and vendor from a TrueType font")
    func readsNames() {
        var names = FontFixture.plain
        names[16] = "Example Sans Display"
        names[17] = "SemiBold"
        let contents = FontFile.parse(Data(FontFixture.font(names, vendor: "EXMP")))
        #expect(contents.format == .trueType)
        #expect(contents.problem == nil)
        let face = try? #require(contents.faces.first)
        #expect(face?.family == "Example Sans Display")
        #expect(face?.style == "SemiBold")
        #expect(face?.legacyFamily == "Example Sans")
        #expect(face?.fullName == "Example Sans Bold")
        #expect(face?.postScriptName == "ExampleSans-Bold")
        #expect(face?.vendorID == "EXMP")
        #expect(face?.appleMarker == nil)
    }

    @Test("a collection gives one face per font")
    func readsCollection() {
        let contents = FontFile.parse(Data(FontFixture.collection([FontFixture.plain, FontFixture.apple])))
        #expect(contents.format == .collection)
        #expect(contents.faces.map(\.postScriptName) == ["ExampleSans-Bold", "SFPro-Italic"])
        #expect(contents.faces.map { $0.appleMarker != nil } == [false, true])
    }

    @Test("Apple's fonts are found by markers inside the file, not by name")
    func appleMarkers() {
        #expect(FontFile.Face(vendorID: "APPL").appleMarker == "OS/2 vendor id APPL")
        #expect(FontFile.Face(copyright: "© 2023 Apple Inc. All rights reserved.").appleMarker?.hasPrefix("copyright:") == true)
        #expect(FontFile.Face(manufacturer: "Apple Computer, Inc.").appleMarker?.hasPrefix("manufacturer:") == true)
        #expect(FontFile.Face(postScriptName: ".SFNS-Regular").appleMarker == "PostScript name .SFNS-Regular")
        // A name like Apple's, or the word apple alone, is not a marker.
        #expect(FontFile.Face(family: "SF Pro", postScriptName: "SFPro-Regular", copyright: "Copyright 2024 Someone").appleMarker == nil)
        #expect(FontFile.Face(copyright: "Apple Pie Type Foundry").appleMarker == nil)
    }

    @Test("web fonts and other files are named, never read as a font")
    func otherFormats() {
        #expect(FontFile.parse(Data("wOF2rest".utf8)).format == .woff2)
        #expect(FontFile.parse(Data("wOFFrest".utf8)).format == .woff)
        #expect(FontFile.parse(Data("hello world".utf8)).format == .unknown)
        #expect(FontFile.parse(Data([0, 1])).problem != nil)
        // A table directory pointing past the end is a problem, not a crash.
        let truncated = Array(FontFixture.font(FontFixture.plain).prefix(30))
        #expect(FontFile.parse(Data(truncated)).faces.isEmpty)
        #expect(FontFile.parse(Data(truncated)).problem != nil)
        #expect(FontFile.isFontFile("A.TTF") && FontFile.isFontFile("b.otc") && !FontFile.isFontFile("c.woff2"))
    }

    // MARK: Source

    @Test("source: a bundled Apple font under any name warns before 2027-10-01 and fails from then")
    func sourceApple() throws {
        let project = try TemporaryProject()
        try FontFixture.write(FontFixture.font(FontFixture.apple), to: project.url.appendingPathComponent("assets/fonts/Brand.ttf"))
        try FontFixture.write(FontFixture.font(FontFixture.plain), to: project.url.appendingPathComponent("assets/fonts/ExampleSans-Bold.ttf"))
        let warn = try #require(AppleFontBundled().evaluate(Self.context(project)).first)
        #expect(warn.severity == .warn)
        #expect(warn.ruleID == "apple-font-bundled")
        #expect(warn.guideline == "2.1")
        #expect(warn.message.contains("ITMS-91182"))
        #expect(warn.file == "assets/fonts/Brand.ttf")
        #expect(warn.detail.joined().contains("assets/fonts/Brand.ttf: SFPro-Italic (copyright:"))
        let fail = try #require(AppleFontBundled().evaluate(Self.context(project, now: Self.afterRejection)).first)
        #expect(fail.severity == .fail)
    }

    @Test("source: no font file is silent, ordinary fonts pass, Android-only fonts are left out, unreadable ones warn")
    func sourceOthers() throws {
        let empty = try TemporaryProject()
        try empty.write("App/App.swift", "@main struct App {}")
        #expect(AppleFontBundled().evaluate(Self.context(empty)).isEmpty)

        let plain = try TemporaryProject()
        try FontFixture.write(FontFixture.font(FontFixture.plain), to: plain.url.appendingPathComponent("ios/App/Fonts/ExampleSans-Bold.ttf"))
        try FontFixture.write(FontFixture.font(FontFixture.apple), to: plain.url.appendingPathComponent("android/app/src/main/assets/fonts/SFPro.ttf"))
        let findings = AppleFontBundled().evaluate(Self.context(plain))
        #expect(findings.map(\.severity) == [.pass])
        #expect(findings.first?.message.contains("none of the 1 font file(s)") == true)

        let broken = try TemporaryProject()
        try broken.write("assets/fonts/Broken.ttf", "not a font")
        #expect(AppleFontBundled().evaluate(Self.context(broken)).map(\.severity) == [.warn])
    }

    // MARK: Built app

    @Test("built app: a bundled Apple font is a finding, an ordinary one passes")
    func builtApp() throws {
        let project = try TemporaryProject()
        let app = project.url.appendingPathComponent("App.app")
        try FontFixture.write(FontFixture.font(FontFixture.apple), to: app.appendingPathComponent("SFPro-Italic.ttf"))
        try FontFixture.write(FontFixture.font(FontFixture.plain), to: app.appendingPathComponent("Fonts/ExampleSans-Bold.ttf"))
        try Data("<plist/>".utf8).write(to: app.appendingPathComponent("Info.plist"))
        let record = ArtifactReview.reviewFonts(app)
        #expect(record.status == .finding)
        #expect(record.evidence.contains { $0.hasPrefix("SFPro-Italic.ttf: SFPro-Italic") })

        let clean = project.url.appendingPathComponent("Clean.app")
        try FontFixture.write(FontFixture.font(FontFixture.plain), to: clean.appendingPathComponent("ExampleSans-Bold.ttf"))
        #expect(ArtifactReview.reviewFonts(clean).status == .pass)
        let none = project.url.appendingPathComponent("None.app")
        try FileManager.default.createDirectory(at: none, withIntermediateDirectories: true)
        #expect(ArtifactReview.reviewFonts(none).reason == "No font files in the bundle")
    }
}
