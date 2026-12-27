import ArgumentParser
import Foundation
import MarketingRenderer
import Testing
@testable import appitool

/// `appitool marketing render|batch|schema|template|validate`. Rendering itself is covered by
/// MarketingRendererTests; these tests check the CLI surface.
@Suite("Marketing Command Tests")
struct MarketingCommandTests {
    private let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // appitoolTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()

    @Test("marketing groups render, batch, schema, template, and validate")
    func configuration() {
        #expect(MarketingCommand.configuration.commandName == "marketing")
        let registered = appitool.configuration.subcommands.map { ObjectIdentifier($0) }
        #expect(registered.contains(ObjectIdentifier(MarketingCommand.self)))
        let subcommands: [String] = MarketingCommand.configuration.subcommands.map { $0._commandName }
        #expect(subcommands == ["render", "batch", "schema", "template", "validate"])
    }

    @Test("render parses every option")
    func renderOptions() throws {
        let command = try #require(try appitool.parseAsRoot([
            "marketing", "render", "--layout", "layout.json", "--content", "content.json", "-o", "out.jpg",
            "--font", "Roboto.ttf", "--fallback-font", "Arabic.ttf", "--fallback-font", "Emoji.ttf",
            "--named-font", "accent=Playfair.ttf", "--named-font", "script=https://example.com/f?v=1",
            "--text-color", "#333333", "--quality", "0.8", "--format", "png", "--rtl",
        ]) as? MarketingRenderCommand)
        #expect(command.layout == "layout.json")
        #expect(command.content == "content.json")
        #expect(command.output == "out.jpg")
        #expect(command.font == "Roboto.ttf")
        #expect(command.fallbackFont == ["Arabic.ttf", "Emoji.ttf"])
        #expect(try MarketingRenderCommand.namedFonts(command.namedFont) == ["accent": "Playfair.ttf", "script": "https://example.com/f?v=1"])
        #expect(command.textColor == "#333333")
        #expect(command.quality == 0.8)
        #expect(command.format == .png)
        #expect(command.rtl)
    }

    @Test("render rejects malformed, reserved and repeated --named-font values", arguments: [
        ["accent"], ["=a.ttf"], ["accent="], ["main=a.ttf"], ["a=1.ttf", "a=2.ttf"],
    ])
    func renderRejectsNamedFonts(_ values: [String]) {
        let options = values.flatMap { ["--named-font", $0] }
        #expect(throws: (any Error).self) {
            _ = try appitool.parseAsRoot(["marketing", "render", "--layout", "l.json", "--content", "c.json"] + options)
        }
    }

    @Test("render defaults: quality 0.9, left-to-right, no font or output")
    func renderDefaults() throws {
        let command = try #require(try appitool.parseAsRoot(["marketing", "render", "--layout", "l.json", "--content", "c.json"]) as? MarketingRenderCommand)
        #expect(command.quality == 0.9)
        #expect(command.format == .jpeg)
        #expect(!command.rtl)
        #expect(command.output == nil)
        #expect(command.font == nil)
        #expect(command.textColor == nil)
        #expect(command.fallbackFont.isEmpty)
    }

    @Test("render needs --layout and --content; old names, positional values, and bad quality are rejected")
    func renderRejects() {
        #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["marketing", "render", "--content", "c.json"]) }
        #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["marketing", "render", "--layout", "l.json"]) }
        #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["marketing", "render", "--scheme", "l.json", "--content", "c.json"]) }
        #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["marketing", "render", "--layout", "l.json", "--config", "c.json"]) }
        #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["marketing", "render", "l.json", "c.json"]) }
        #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["marketing", "render", "--layout", "l.json", "--content", "c.json", "--quality", "1.5"]) }
        #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["marketing", "render", "-s", "l.json", "-c", "c.json"]) }
        #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["marketing", "render", "--layout", "l.json", "--content", "c.json", "--format", "gif"]) }
    }

    @Test("validate takes the layout as --layout, never positionally")
    func validateOptions() throws {
        let command = try #require(try appitool.parseAsRoot(["marketing", "validate", "--layout", "layout.json"]) as? MarketingValidateCommand)
        #expect(command.layout == "layout.json")
        #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["marketing", "validate", "layout.json"]) }
    }

    @Test("validate accepts the example layouts served by the docs site")
    func validateExampleLayouts() async throws {
        for name in ["large-header", "small-header", "top-screenshot", "centered-shadow"] {
            let path = repoRoot.appendingPathComponent("docs/public/marketing/layouts/\(name).json").path
            let command = try MarketingValidateCommand.parse(["--layout", path])
            try await command.execute()
        }
    }

    @Test("validate fails for a missing layout")
    func validateMissingLayout() async throws {
        let command = try MarketingValidateCommand.parse(["--layout", "/nonexistent/layout.json"])
        await #expect(throws: (any Error).self) { try await command.execute() }
    }

    @Test("template writes an empty content JSON with every key")
    func templateWritesEveryKey() async throws {
        let folder = try TestFiles.makeTempDir()
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent("nested/content.json")
        let command = try #require(try appitool.parseAsRoot(["marketing", "template", "-o", output.path]) as? MarketingTemplateCommand)
        try await command.execute()
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: output)) as? [String: Any])
        let keys: Set<String> = Set(json.keys)
        let expected: Set<String> = ["width", "height", "header", "images", "footer", "tags", "bg_color", "bg_gradient", "bg_image", "bezel", "laurel"]
        #expect(keys == expected)
    }

    @Test("template -t batch writes a manifest the batch command can read")
    func templateWritesBatchManifest() async throws {
        let folder = try TestFiles.makeTempDir()
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent("marketing.json")
        let command = try #require(try appitool.parseAsRoot(["marketing", "template", "-t", "batch", "-o", output.path]) as? MarketingTemplateCommand)
        #expect(command.type == .batch)
        try await command.execute()
        _ = try MarketingBatchManifest.decode(from: Data(contentsOf: output))
        #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["marketing", "template", "-t", "layout"]) }
    }

    @Test("batch parses every option; the manifest is -f/--file, never positional")
    func batchOptions() throws {
        let command = try #require(try appitool.parseAsRoot([
            "marketing", "batch", "-f", "m.json", "-o", "out", "--locale", "en-US", "--locale", "tr", "-n", "01-hero",
            "--target", "iphone", "--target", "ipad", "--dry-run",
        ]) as? MarketingBatchCommand)
        #expect(command.file == "m.json")
        #expect(command.output == "out")
        #expect(command.locale == ["en-US", "tr"])
        #expect(command.name == ["01-hero"])
        #expect(command.target == ["iphone", "ipad"])
        #expect(command.dryRun)
        let defaults = try #require(try appitool.parseAsRoot(["marketing", "batch", "--file", "m.json"]) as? MarketingBatchCommand)
        #expect(defaults.output == nil && defaults.locale.isEmpty && defaults.name.isEmpty && defaults.target.isEmpty && !defaults.dryRun)
        #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["marketing", "batch", "m.json"]) }
        #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["marketing", "batch"]) }
    }

    @Test("batch --dry-run plans the docs example without writing")
    func batchDryRun() async throws {
        let path = repoRoot.appendingPathComponent("docs/public/marketing/examples/batch-manifest.json").path
        let folder = try TestFiles.makeTempDir()
        defer { try? FileManager.default.removeItem(at: folder) }
        let command = try MarketingBatchCommand.parse(["-f", path, "-o", folder.path, "--dry-run"])
        try await command.execute()
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test("schema takes the document as -t/--type, never positionally, and defaults to both")
    func schemaOptions() throws {
        let layout = try #require(try appitool.parseAsRoot(["marketing", "schema", "-t", "layout"]) as? MarketingSchemaCommand)
        #expect(layout.type == .layout)
        let content = try #require(try appitool.parseAsRoot(["marketing", "schema", "--type", "content"]) as? MarketingSchemaCommand)
        #expect(content.type == .content)
        let both = try #require(try appitool.parseAsRoot(["marketing", "schema"]) as? MarketingSchemaCommand)
        #expect(both.type == nil)
        #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["marketing", "schema", "layout"]) }
        #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["marketing", "schema", "-t", "theme"]) }
    }

    @Test("schema prints without failing for every document")
    func schemaExecutes() async throws {
        for arguments in [["-t", "layout"], ["-t", "content"], ["-t", "batch"], []] {
            let command = try MarketingSchemaCommand.parse(arguments)
            try await command.execute()
        }
    }
}
