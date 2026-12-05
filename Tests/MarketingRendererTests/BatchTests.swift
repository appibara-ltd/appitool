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
        (##""version": 1"##, ##""version": 2"##, "unsupported version 2"),
        (##""name": "02-more""##, ##""name": "01-hero""##, "slide name \"01-hero\" is used twice"),
        (##""text_color": "#000000""##, ##""text_colour": "#000000""##, "render has unknown keys text_colour"),
        (##""tr": { "content": { "header""##, ##""de": { "content": { "header""##, "has texts for \"de\""),
        (##""path": "google/{locale}/phone""##, ##""path": "apple/{locale}/iphone-67""##, "again"),
        (##""footer": "More""##, ##""footer": 5"##, "slide \"02-more\", locale en"),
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

    @Test func unknownFilterNamesAreErrors() async throws {
        let url = try manifest(basic)
        await #expect(throws: MarketingRenderError.self) { _ = try await MarketingBatch.plan(manifest: url.path, locales: ["de"]) }
        await #expect(throws: MarketingRenderError.self) { _ = try await MarketingBatch.plan(manifest: url.path, slides: ["03"]) }
    }

    @Test func templateAndDocsExampleArePlannable() async throws {
        _ = try MarketingBatchManifest.decode(from: Data(MarketingBatchManifest.template.utf8))
        let jobs = try await MarketingBatch.plan(manifest: marketingExamplesRoot.appendingPathComponent("examples/batch-manifest.json").path)
        #expect(jobs.count == 8)
    }
}
