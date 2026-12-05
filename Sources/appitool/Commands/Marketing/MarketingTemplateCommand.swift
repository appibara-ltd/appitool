import ArgumentParser
import Foundation
import MarketingRenderer
import Rainbow

/// Which starting file `marketing template` prints.
enum MarketingTemplateType: String, ExpressibleByArgument, CaseIterable {
    case content, batch
}

/// Prints (or writes) an empty content JSON with every key present, or an example batch
/// manifest, as a starting point.
struct MarketingTemplateCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "template",
        abstract: "Print an empty content JSON with every key present, or an example batch manifest.",
        discussion: """
        Examples:
          appitool marketing template -o promo.json
          appitool marketing template -t batch -o marketing.json
        """
    )

    @Option(name: .shortAndLong, help: "Which template: content (every content key, empty) or batch (an example manifest).")
    var type: MarketingTemplateType = .content

    @Option(name: .shortAndLong, help: "Write the template to this file instead of printing it.")
    var output: String?

    func execute() async throws {
        let json: Data
        switch type {
        case .content: json = try MarketingContent.emptyTemplate.encodedJSON()
        case .batch: json = Data(MarketingBatchManifest.template.utf8)
        }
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
        Log("🟢 \(type == .batch ? "Batch manifest" : "Content") template saved to: \(url.path)".green)
    }
}
