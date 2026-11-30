import ArgumentParser
import Foundation
import AppStoreConnectAPI
import AppleServices
import Rainbow

struct AppleListCategoriesCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "Lists App Store category and subcategory IDs for a platform (values for the apple metadata category files)."
    )

    @OptionGroup
    var appleCredentials: AppleCredentialsOptions

    @Option(name: .shortAndLong, help: "Target platform (ios, macos, tvos, visionos). Defaults to ios.")
    var platform: String = "ios"

    func execute() async throws {
        let parsedPlatform = try AppleTypeMapper.parsePlatform(platform)
        let service = try appleCredentials.requireService()

        Log("🔍 Fetching App Store categories (\(parsedPlatform.rawValue))...".dim)
        let categories = try await service.fetchCategories(platform: parsedPlatform)
        if categories.isEmpty {
            Log("🟡 No App Store categories found for \(parsedPlatform.rawValue).".yellow)
            return
        }

        Log("\nFound \(categories.count) categor\(categories.count == 1 ? "y" : "ies"):".bold)
        for category in categories {
            Log("  • ".green + category.id.bold)
            for subcategory in category.subcategoryIds {
                Log("    ◦ \(subcategory)".dim)
            }
        }
        Log("\n💡 Use these IDs in primary_category.txt / secondary_category.txt (subcategories in *_subcategory_one|two.txt), then run 'appitool apple metadata upload'.".dim)
        Log("")
    }
}
