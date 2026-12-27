import ArgumentParser
import Foundation
import MarketingRenderer
import Rainbow

/// Renders every slide × locale × target of a batch manifest with `MarketingBatch`.
struct MarketingBatchCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "batch",
        abstract: "Render many marketing images (slides × locales × sizes) from one manifest.",
        discussion: """
        Writes <output>/<target path>/<slide name>.jpg (.png with render.format "png"). With target paths such as apple/{locale}/iphone-67
        and google/{locale}/phone, the output is the tree `apple assets upload` and `google assets upload` read.
        A target with its own `slides` list numbers its files in that order: 01-<slide name>.jpg.
        Everything is checked before the first image is written. Print a starting manifest with
        `appitool marketing template -t batch` and its keys with `appitool marketing schema -t batch`.

        Examples:
          appitool marketing batch -f marketing.json
          appitool marketing batch -f marketing.json --locale en-US -n 01-hero --dry-run
          appitool marketing batch -f marketing.json --target iphone --target ipad
          appitool marketing batch -f marketing.json -o ./store && appitool apple assets upload -f ./store/apple --sync
        """
    )

    @Option(name: .shortAndLong, help: "Batch manifest JSON.")
    var file: String

    @Option(name: .shortAndLong, help: "Output folder. Defaults to the manifest's output (relative to the manifest).")
    var output: String?

    @Option(name: .long, help: "Render only this locale. Repeat for more.")
    var locale: [String] = []

    @Option(name: .shortAndLong, help: "Render only this slide (by name). Repeat for more.")
    var name: [String] = []

    @Option(name: .long, help: "Render only this target (by its name in the manifest). Repeat for more.")
    var target: [String] = []

    @Flag(name: .long, help: "List the images that would be written without rendering them.")
    var dryRun: Bool = false

    func execute() async throws {
        let jobs = try await MarketingBatch.plan(manifest: file, output: output, locales: locale, slides: name, targets: target) {
            Log("🟡 \($0)".yellow)
        }
        let slides = Set(jobs.map(\.slide)).count, locales = Set(jobs.map(\.locale)).count, targets = Set(jobs.map { $0.target }).count
        if dryRun {
            for job in jobs { Log("  \(job.outputURL.path) (\(job.content.width)x\(job.content.height))") }
            Log("🟡 Dry run: \(jobs.count) image(s) would be written. Nothing was rendered.".yellow)
            return
        }
        Log("🔄 Rendering \(jobs.count) image(s): \(slides) slide(s), \(locales) locale(s), \(targets) folder(s)...")
        var done = 0
        try await MarketingBatch.render(jobs) { job, warnings in
            done += 1
            Log("  [\(done)/\(jobs.count)] \(job.outputURL.path)")
            for warning in warnings {
                Log("  🟡 \(job.slide) · \(job.locale) · \(job.target): \(warning)".yellow)
            }
        }
        Log("🟢 Rendered \(jobs.count) image(s).".green)
    }
}
