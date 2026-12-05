import ArgumentParser
import Foundation
import MarketingRenderer
import Rainbow

/// Checks a layout JSON the way `render` reads it: every key present, values in range,
/// frames inside the canvas.
struct MarketingValidateCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "validate",
        abstract: "Check a layout JSON from a file path or URL."
    )

    @Option(name: .long, help: "Layout JSON as a file path, file:// URL or http(s) URL.")
    var layout: String

    func execute() async throws {
        let definition = try await MarketingLayout.load(from: layout)
        let canvas = "\(Int(definition.canvas.width))x\(Int(definition.canvas.height))"
        Log("🟢 Layout is valid: \(canvas) canvas, \(definition.images.count) image slot(s).".green)
    }
}
