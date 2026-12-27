import Foundation
import Testing
@testable import MarketingRenderer

/// Writes `files` (relative path → contents) into a new temporary folder.
private func folder(_ files: [String: Data]) throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("MarketingBatchTests-\(UUID().uuidString)")
    for (path, data) in files {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }
    return root
}

private let layoutJSON = try! Data(contentsOf: marketingExamplesRoot.appendingPathComponent("layouts/large-header.json"))
private let shot = solidPNG(width: 100, height: 200, red: 0, green: 0, blue: 1)

private func manifest(_ json: String, files: [String: Data] = [:]) throws -> URL {
    let root = try folder(files.merging(["layout.json": layoutJSON, "shots/en/a.png": shot, "shots/tr/a.png": shot, "marketing.json": Data(json.utf8)]) { $1 })
    return root.appendingPathComponent("marketing.json")
}

private let basic = """
{
  "version": 1,
  "output": "out",
  "render": { "font": "\(TestFont.roboto.path)", "text_color": "#000000" },
  "content": { "bg_color": "#FFFFFF", "images": [{ "path": "shots/{locale}/a.png" }] },
  "locales": { "en": {}, "tr": { "content": { "bg_color": "#EEEEEE" } } },
  "targets": [
    { "path": "apple/{locale}/iphone-67", "width": 1290, "height": 2796 },
    { "path": "google/{locale}/phone", "width": 1080, "height": 1920 }
  ],
  "slides": [
    {
      "name": "01-hero", "layout": "layout.json",
      "locales": { "en": { "content": { "header": "Hello" } }, "tr": { "content": { "header": [{ "text": "Merhaba", "weight": "black" }] } } }
    },
    { "name": "02-more", "layout": "layout.json", "content": { "footer": "More" } }
  ]
}
"""

@Suite struct BatchTests {
    @Test func mergesJSONObjectsAndReplacesEverythingElse() {
        let base = JSONValue.object(["a": .number(1), "nested": .object(["x": .string("1"), "y": .string("2")]), "list": .array([.number(1)])])
        let top = JSONValue.object(["nested": .object(["y": .string("3")]), "list": .array([.number(2)]), "b": .bool(true)])
        #expect(base.merged(with: top) == .object([
            "a": .number(1), "nested": .object(["x": .string("1"), "y": .string("3")]), "list": .array([.number(2)]), "b": .bool(true),
        ]))
        #expect(JSONValue.object(["p": .array([.string("a/{locale}/b")])]).replacing("{locale}", with: "tr") == .object(["p": .array([.string("a/tr/b")])]))
    }

    /// `render.format` "png" (here per target) changes the output extension and encoding.
    @Test func pngFormatWritesPNGFiles() async throws {
        let json = basic.replacingOccurrences(
            of: ##"{ "path": "google/{locale}/phone", "width": 1080, "height": 1920 }"##,
            with: ##"{ "path": "google/{locale}/phone", "width": 1080, "height": 1920, "render": { "format": "PNG" } }"##
        )
        #expect(json != basic)
        let url = try manifest(json)
        let jobs = try await MarketingBatch.plan(manifest: url.path, locales: ["en"], slides: ["01-hero"])
        #expect(jobs.map(\.outputURL.lastPathComponent) == ["01-hero.jpg", "01-hero.png"])
        try await MarketingBatch.render(jobs)
        let png = try Data(contentsOf: jobs[1].outputURL)
        #expect([UInt8](png.prefix(4)) == [0x89, 0x50, 0x4E, 0x47])
        #expect(png[25] == 2)
    }

    @Test func plansEverySlideLocaleAndTarget() async throws {
        let url = try manifest(basic)
        let jobs = try await MarketingBatch.plan(manifest: url.path)
        let root = url.deletingLastPathComponent().appendingPathComponent("out").standardizedFileURL.path
        #expect(jobs.map { String($0.outputURL.path.dropFirst(root.count)) } == [
            "/apple/en/iphone-67/01-hero.jpg", "/google/en/phone/01-hero.jpg", "/apple/tr/iphone-67/01-hero.jpg", "/google/tr/phone/01-hero.jpg",
            "/apple/en/iphone-67/02-more.jpg", "/google/en/phone/02-more.jpg", "/apple/tr/iphone-67/02-more.jpg", "/google/tr/phone/02-more.jpg",
        ])
        let trHero = try #require(jobs.first { $0.slide == "01-hero" && $0.locale == "tr" && $0.target == "google/tr/phone" })
        #expect(trHero.content.width == 1080 && trHero.content.height == 1920)
        #expect(trHero.content.bgColor == "#EEEEEE")
        #expect(trHero.content.header.spans == [TextSpan(text: "Merhaba", weight: .black)])
        #expect(trHero.content.images.map(\.path) == ["shots/tr/a.png"])
        #expect(trHero.options.textColor == "#000000")
        #expect(trHero.options.baseDirectory?.standardizedFileURL == url.deletingLastPathComponent().standardizedFileURL)
        // Filters.
        let filtered = try await MarketingBatch.plan(manifest: url.path, locales: ["tr"], slides: ["02-more"])
        #expect(filtered.map(\.target) == ["apple/tr/iphone-67", "google/tr/phone"])
    }

    @Test func rendersEveryImage() async throws {
        let url = try manifest(basic)
        let jobs = try await MarketingBatch.plan(manifest: url.path, locales: ["en"])
        var written: [String] = []
        try await MarketingBatch.render(jobs, concurrency: 2) { job, _ in written.append(job.outputURL.path) }
        #expect(Set(written) == Set(jobs.map(\.outputURL.path)))
        for job in jobs {
            let image = try DecodedImage(try Data(contentsOf: job.outputURL))
            #expect(image.width == job.content.width && image.height == job.content.height)
        }
    }

    @Test(arguments: [
        (##""version": 1"##, ##""version": 3"##, "unsupported version 3"),
        (##""name": "02-more""##, ##""name": "01-hero""##, "slide name \"01-hero\" is used twice"),
        (##""text_color": "#000000""##, ##""text_colour": "#000000""##, "render has unknown keys text_colour"),
        (##""tr": { "content": { "header""##, ##""de": { "content": { "header""##, "has texts for \"de\""),
        (##""path": "google/{locale}/phone""##, ##""path": "apple/{locale}/iphone-67""##, "again"),
        (##""footer": "More""##, ##""footer": 5"##, "slide \"02-more\", locale en"),
        (##""text_color": "#000000""##, ##""text_color": "#000000", "format": "gif""##, "render.format must be \"jpeg\" or \"png\", got \"gif\""),
        (##""bg_color": "#EEEEEE""##, ##""bg_color": "transparent""##, "JPEG can't store"),
    ])
    func invalidManifestsFailBeforeRendering(_ change: (from: String, to: String, message: String)) async throws {
        #expect(basic.contains(change.from))
        let url = try manifest(basic.replacingOccurrences(of: change.from, with: change.to))
        await #expect {
            _ = try await MarketingBatch.plan(manifest: url.path)
        } throws: { error in
            guard case .invalidManifest(let message) = error as? MarketingRenderError else { return false }
            return message.contains(change.message)
        }
    }

    @Test func namedTargetsOverrideLayoutRenderAndContent() async throws {
        let json = """
        {
          "version": 1,
          "render": { "font": "\(TestFont.roboto.path)", "text_color": "#000000" },
          "content": { "bg_color": "#FFFFFF", "images": [{ "path": "shots/{locale}/a.png" }] },
          "locales": { "en": {} },
          "targets": [
            { "path": "phone/{locale}", "width": 1290, "height": 2796 },
            { "name": "tablet", "path": "tablet/{locale}", "width": 2048, "height": 2732, "layout": "tablet.json",
              "render": { "text_color": "#111111" }, "content": { "bg_color": "#222222", "images": [{ "path": "shots/{locale}/tablet.png" }] } }
          ],
          "slides": [
            { "name": "01", "layout": "layout.json", "content": { "header": "One" } },
            { "name": "02", "layout": "layout.json", "content": { "header": "Two" },
              "targets": { "tablet": { "layout": "tablet-text.json", "render": { "quality": 0.5 }, "content": { "images": [] } } } }
          ]
        }
        """
        let small = try Data(contentsOf: marketingExamplesRoot.appendingPathComponent("layouts/small-header.json"))
        let top = try Data(contentsOf: marketingExamplesRoot.appendingPathComponent("layouts/top-screenshot.json"))
        let url = try manifest(json, files: ["tablet.json": small, "tablet-text.json": top, "shots/en/tablet.png": shot])
        let jobs = try await MarketingBatch.plan(manifest: url.path)
        let layouts = (
            large: try MarketingLayout.decode(from: layoutJSON), small: try MarketingLayout.decode(from: small), top: try MarketingLayout.decode(from: top)
        )
        func job(_ slide: String, _ target: String) throws -> MarketingBatchJob { try #require(jobs.first { $0.slide == slide && $0.target == target }) }

        // Unnamed target: the slide's layout and the shared settings.
        let phone = try job("01", "phone/en")
        #expect(phone.layout == layouts.large && phone.content.bgColor == "#FFFFFF" && phone.options.textColor == "#000000")
        // Named target: its layout, render and content (content arrays replace the shared ones).
        let tablet = try job("01", "tablet/en")
        #expect(tablet.layout == layouts.small)
        #expect(tablet.content.width == 2048 && tablet.content.bgColor == "#222222" && tablet.content.header.plainText == "One")
        #expect(tablet.content.images.map(\.path) == ["shots/en/tablet.png"])
        #expect(tablet.options.textColor == "#111111")
        // A slide's own settings for the target win over the target's.
        let tabletText = try job("02", "tablet/en")
        #expect(tabletText.layout == layouts.top && tabletText.content.images.isEmpty && tabletText.options.jpegQuality == 0.5)
        #expect(tabletText.options.textColor == "#111111" && tabletText.content.bgColor == "#222222")
    }

    @Test(arguments: [
        (##""name": "tablet", "path""##, ##""name": "phone", "path""##, "has settings for target \"tablet\", but no target has that name"),
        (##""path": "phone/{locale}","##, ##""name": "tablet", "path": "phone/{locale}","##, "target name \"tablet\" is used twice"),
        (##""render": { "quality": 0.5 }"##, ##""render": { "qualty": 0.5 }"##, "slide \"02\" targets.tablet.render has unknown keys qualty"),
        (##""layout": "tablet.json""##, ##""layout": "missing.json""##, "slide \"01\", target tablet/{locale}"),
    ])
    func invalidTargetOverridesFailBeforeRendering(_ change: (from: String, to: String, message: String)) async throws {
        let json = """
        {
          "version": 1,
          "render": { "font": "\(TestFont.roboto.path)" },
          "content": { "images": [{ "path": "shots/{locale}/a.png" }] },
          "locales": { "en": {} },
          "targets": [
            { "path": "phone/{locale}", "width": 1290, "height": 2796 },
            { "name": "tablet", "path": "tablet/{locale}", "width": 2048, "height": 2732, "layout": "tablet.json" }
          ],
          "slides": [
            { "name": "01", "layout": "layout.json" },
            { "name": "02", "layout": "layout.json", "targets": { "tablet": { "render": { "quality": 0.5 } } } }
          ]
        }
        """
        #expect(json.contains(change.from))
        let url = try manifest(json.replacingOccurrences(of: change.from, with: change.to), files: ["tablet.json": layoutJSON])
        await #expect {
            _ = try await MarketingBatch.plan(manifest: url.path)
        } throws: { error in
            guard case .invalidManifest(let message) = error as? MarketingRenderError else { return false }
            return message.contains(change.message)
        }
    }

    /// Own slides, order and texts per target; `plain` has no `slides` and keeps the slide names.
    private static let ownSlides = """
    {
      "version": 2,
      "render": { "font": "\(TestFont.roboto.path)", "text_color": "#000000" },
      "content": { "bg_color": "#FFFFFF" },
      "locales": { "en": {}, "tr": {} },
      "targets": [
        { "name": "phone", "path": "phone/{locale}", "width": 1290, "height": 2796, "slides": ["a", "b"] },
        { "name": "tablet", "path": "tablet/{locale}", "width": 2048, "height": 2732, "slides": ["c", " a "] },
        { "name": "plain", "path": "plain/{locale}", "width": 1080, "height": 1920 }
      ],
      "slides": [
        { "name": "a", "layout": "layout.json",
          "locales": { "en": { "content": { "header": "Hello" } }, "tr": { "content": { "header": "Merhaba" } } },
          "targets": { "tablet": {
            "render": { "quality": 0.5 }, "content": { "footer": "Tablet" },
            "locales": { "tr": { "render": { "quality": 0.7 }, "content": { "header": "Selam" } } }
          } } },
        { "name": "b", "layout": "layout.json" },
        { "name": "c", "layout": "layout.json" }
      ]
    }
    """

    @Test func targetsRenderTheirOwnSlidesInOrder() async throws {
        let url = try manifest(Self.ownSlides)
        func files(_ jobs: [MarketingBatchJob]) -> Set<String> { Set(jobs.map { "\($0.target)/\($0.outputURL.lastPathComponent)" }) }
        let english = try await MarketingBatch.plan(manifest: url.path, locales: ["en"])
        #expect(english.count == 7)
        #expect(files(english) == [
            "phone/en/01-a.jpg", "phone/en/02-b.jpg", "tablet/en/01-c.jpg", "tablet/en/02-a.jpg", "plain/en/a.jpg", "plain/en/b.jpg", "plain/en/c.jpg",
        ])
        // Filters pick images but never renumber them.
        let picked = try await MarketingBatch.plan(manifest: url.path, locales: ["en"], slides: ["a"], targets: ["tablet", "phone"])
        #expect(files(picked) == ["phone/en/01-a.jpg", "tablet/en/02-a.jpg"])
        #expect(picked.allSatisfy { $0.slide == "a" })
    }

    @Test func slideTargetLocalesWinOverEverythingElse() async throws {
        let jobs = try await MarketingBatch.plan(manifest: try manifest(Self.ownSlides).path, slides: ["a"])
        func job(_ target: String) throws -> MarketingBatchJob { try #require(jobs.first { $0.target == target }) }
        let turkish = try job("tablet/tr"), english = try job("tablet/en"), phone = try job("phone/tr")
        #expect(turkish.content.header.plainText == "Selam" && turkish.content.footer.plainText == "Tablet" && turkish.options.jpegQuality == 0.7)
        #expect(english.content.header.plainText == "Hello" && english.options.jpegQuality == 0.5)
        #expect(phone.content.header.plainText == "Merhaba" && phone.content.footer.plainText.isEmpty && phone.options.jpegQuality == 0.9)
    }

    @Test func slideTargetLocalesNeedVersion2() async throws {
        let json = basic.replacingOccurrences(of: #""content": { "footer": "More" } }"#, with: #""targets": { "phone": { "locales": { "en": {} } } } }"#)
            .replacingOccurrences(of: #"{ "path": "google/{locale}/phone""#, with: #"{ "name": "phone", "path": "google/{locale}/phone""#)
        #expect(json.contains(#""locales": { "en": {} } } } }"#) && json.contains(#""name": "phone""#))
        let version1 = try manifest(json)
        await #expect {
            _ = try await MarketingBatch.plan(manifest: version1.path)
        } throws: { error in
            guard case .invalidManifest(let message) = error as? MarketingRenderError else { return false }
            return message.contains("slide \"02-more\": targets.<name>.locales needs \"version\": 2")
        }
        let version2 = try manifest(json.replacingOccurrences(of: #""version": 1"#, with: #""version": 2"#))
        #expect(try await MarketingBatch.plan(manifest: version2.path).count == 8)
    }

    @Test func emptySlidesListRendersNothingAndWarns() async throws {
        let url = try manifest(Self.ownSlides.replacingOccurrences(of: #""slides": ["a", "b"]"#, with: #""slides": []"#))
        var warnings: [String] = []
        let jobs = try await MarketingBatch.plan(manifest: url.path, locales: ["en"]) { warnings.append($0) }
        #expect(Set(jobs.map(\.target)) == ["tablet/en", "plain/en"])
        #expect(warnings == ["target \"phone\" has an empty slides list; nothing is rendered for it"])
        // Not chosen: no warning. Only the empty one: nothing to render.
        warnings = []
        _ = try await MarketingBatch.plan(manifest: url.path, targets: ["tablet"]) { warnings.append($0) }
        #expect(warnings.isEmpty)
        await #expect(throws: MarketingRenderError.self) { _ = try await MarketingBatch.plan(manifest: url.path, targets: ["phone"]) }
    }

    /// Editors may keep keys of their own in the manifest.
    @Test func unknownKeysAreIgnored() async throws {
        let json = Self.ownSlides
            .replacingOccurrences(of: ##""content": { "bg_color": "#FFFFFF" }"##, with: ##""content": { "bg_color": "#FFFFFF", "panorama": { "x": 1 }, "baked": true, "across": [1] }"##)
            .replacingOccurrences(of: #""slides": ["a", "b"] }"#, with: #""slides": ["a", "b"], "link": "x", "base": { "content": { "bg_color": 5 }, "render": { "qualty": 1 } } }"#)
            .replacingOccurrences(of: #"{ "name": "b","#, with: #"{ "name": "b", "row": "r1", "sync": ["header"], "own": { "content": 1, "render": { "qualty": 1 } },"#)
        for key in ["panorama", "baked", "across", "link", "base", "row", "sync", "own"] { #expect(json.contains("\"\(key)\"")) }
        let changed = try await MarketingBatch.plan(manifest: try manifest(json).path)
        let plain = try await MarketingBatch.plan(manifest: try manifest(Self.ownSlides).path)
        #expect(changed.map(\.target) == plain.map(\.target) && changed.map(\.content) == plain.map(\.content))
        #expect(changed.map(\.outputURL.lastPathComponent) == plain.map(\.outputURL.lastPathComponent))
    }

    @Test func numbersKeepTwoDigitsAndUnusedSlidesAreNotLoaded() async throws {
        let names = (1...10).map { "s\($0)" }
        let slides = names.map { "{ \"name\": \"\($0)\", \"layout\": \"layout.json\" }" } + ["{ \"name\": \"unused\", \"layout\": \"missing.json\" }"]
        let list = names.map { "\"\($0)\"" }.joined(separator: ", ")
        let url = try manifest("""
        {
          "version": 2, "render": { "font": "\(TestFont.roboto.path)" }, "content": { "bg_color": "#FFFFFF" }, "locales": { "en": {} },
          "targets": [{ "path": "phone/{locale}", "width": 1290, "height": 2796, "slides": [\(list)] }],
          "slides": [\(slides.joined(separator: ", "))]
        }
        """)
        let jobs = try await MarketingBatch.plan(manifest: url.path)
        #expect(jobs.count == 10)
        #expect(jobs.first?.outputURL.lastPathComponent == "01-s1.jpg" && jobs.last?.outputURL.lastPathComponent == "10-s10.jpg")
    }

    @Test(arguments: [
        (##""version": 2"##, ##""version": 1"##, "target phone/{locale}: slides needs \"version\": 2"),
        (##""slides": ["a", "b"]"##, ##""slides": ["a", "x"]"##, "slides names \"x\", which is not in the manifest's slides"),
        (##""slides": ["a", "b"]"##, ##""slides": ["a", "a"]"##, "slides names \"a\" twice"),
        (##""locales": { "tr": { "render""##, ##""locales": { "de": { "render""##, "has texts for \"de\" in targets.tablet"),
        (##""quality": 0.7"##, ##""qualty": 0.7"##, "targets.tablet.locales.tr.render has unknown keys qualty"),
    ])
    func invalidSlidesPerTargetFailBeforeRendering(_ change: (from: String, to: String, message: String)) async throws {
        #expect(Self.ownSlides.contains(change.from))
        let url = try manifest(Self.ownSlides.replacingOccurrences(of: change.from, with: change.to))
        await #expect {
            _ = try await MarketingBatch.plan(manifest: url.path)
        } throws: { error in
            guard case .invalidManifest(let message) = error as? MarketingRenderError else { return false }
            return message.contains(change.message)
        }
    }

    @Test(arguments: [
        ([String](), ["watch"], "target \"watch\" is not in the manifest (phone, plain, tablet)"),
        (["c"], ["phone"], "nothing to render"),
    ])
    func targetFilterErrors(_ filter: (slides: [String], targets: [String], message: String)) async throws {
        let url = try manifest(Self.ownSlides)
        await #expect {
            _ = try await MarketingBatch.plan(manifest: url.path, slides: filter.slides, targets: filter.targets)
        } throws: { error in
            guard case .invalidManifest(let message) = error as? MarketingRenderError else { return false }
            return message.contains(filter.message)
        }
    }

    @Test func unknownFilterNamesAreErrors() async throws {
        let url = try manifest(basic)
        await #expect(throws: MarketingRenderError.self) { _ = try await MarketingBatch.plan(manifest: url.path, locales: ["de"]) }
        await #expect(throws: MarketingRenderError.self) { _ = try await MarketingBatch.plan(manifest: url.path, slides: ["03"]) }
    }

    @Test func templateAndDocsExampleArePlannable() async throws {
        _ = try MarketingBatchManifest.decode(from: Data(MarketingBatchManifest.template.utf8))
        let jobs = try await MarketingBatch.plan(manifest: marketingExamplesRoot.appendingPathComponent("examples/batch-manifest.json").path)
        #expect(jobs.count == 8)
        let own = try await MarketingBatch.plan(manifest: marketingExamplesRoot.appendingPathComponent("examples/slides-per-target-manifest.json").path)
        #expect(own.count == 8)
    }
}
