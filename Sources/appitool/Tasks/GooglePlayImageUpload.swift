import Foundation
import GoogleServices
import Rainbow

/// Uploads images one by one into an open Google Play edit and logs each one as soon as Google has it.
struct GooglePlayImageUpload {
    let service: GooglePlayService
    let packageName: String
    let editId: String
    /// How many images the whole edit uploads.
    let total: Int
    private(set) var uploaded = 0

    init(service: GooglePlayService, packageName: String, editId: String, total: Int) {
        self.service = service
        self.packageName = packageName
        self.editId = editId
        self.total = total
    }

    static func label(language: String, imageType: GooglePlayImageType) -> String {
        "[\(language) | \(imageType.cliKey)]"
    }

    /// An image that fails stops the edit, so the error names the image and says that nothing was changed.
    mutating func upload(_ file: URL, language: String, imageType: GooglePlayImageType) async throws -> GooglePlayImage {
        let name = "\(Self.label(language: language, imageType: imageType)) \(file.lastPathComponent)"
        let image: GooglePlayImage
        do {
            image = try await service.uploadImage(
                packageName: packageName,
                editId: editId,
                language: language,
                imageType: imageType,
                fileUrl: file
            )
        } catch let error as CancellationError {
            throw error
        } catch {
            throw CommandError(
                "\(name) (image \(uploaded + 1) of \(total)) couldn't be uploaded: \(error.localizedDescription)",
                hint: "Nothing was changed on Google Play: the edit wasn't committed, so the images uploaded before this one were dropped too."
            )
        }
        uploaded += 1
        Log("  ✅ \(name): ID \(image.id) (\(uploaded)/\(total))".green)
        return image
    }

    static func logFinishing(validateOnly: Bool) {
        Log((validateOnly ? "🔎 Validating the edit..." : "📦 Committing the edit...").dim)
    }
}
