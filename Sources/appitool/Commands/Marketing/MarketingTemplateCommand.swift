import ArgumentParser
import Foundation
import MarketingRenderer
import Rainbow

/// Prints (or writes) an empty content JSON with every key present, as a starting point.
struct MarketingTemplateCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "template",
        abstract: "Print an empty content JSON with every key present."
    )

    @Option(name: .shortAndLong, help: "Write the template to this file instead of printing it.")
    var output: String?

    func execute() async throws {
        let json = try MarketingContent.emptyTemplate.encodedJSON()
        guard let output else {
            Log(String(decoding: json, as: UTF8.self), terminator: "")
            return
        }
        let url = URL(fileURLWithPath: (output as NSString).expandingTildeInPath)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try json.write(to: url)
        } catch {
            throw CommandError("Could not write \(url.path): \(error.localizedDescription)")
        }
        Log("🟢 Content template saved to: \(url.path)".green)
    }
}
