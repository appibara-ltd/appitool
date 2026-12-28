import Foundation

/// The folder `product-pages export` makes, the same for both stores: `<locale>/<type>/01_….png` in store order
/// and `listing.csv` with the texts.
struct ProductPageExport: Sendable {
    struct Slot: Sendable {
        let locale: String
        let type: String
        let files: [URL]
    }

    let pageFolder: URL
    let slots: [Slot]
    let texts: ProductPageTexts

    var imageCount: Int { slots.reduce(0) { $0 + $1.files.count } }

    /// `-o`, or a folder with this name in the current directory.
    static func folder(output: String?, defaultName: String) -> URL {
        ScreenshotFileResolver.expandPath(CLIValues.trimmedNonEmpty(output) ?? defaultName)
    }

    /// Fails when `folder` already has files, so an export never replaces anything. Reads only.
    func check(_ folder: URL) throws {
        if (folder.path + "/").hasPrefix(pageFolder.standardizedFileURL.path + "/") {
            throw CommandError("The export can't be inside the page's own folder \(pageFolder.path).", hint: "Choose another folder with -o, --output.")
        }
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isDirectory) else { return }
        guard isDirectory.boolValue else {
            throw CommandError("\(folder.path) is a file, not a folder.", hint: "Choose another folder with -o, --output.")
        }
        guard try fm.contentsOfDirectory(atPath: folder.path).allSatisfy({ $0 == ".DS_Store" }) else {
            throw CommandError(
                "\(folder.path) already has files; nothing was written.",
                hint: "Choose another folder with -o, --output, or delete this one first. If you edited its \(ProductPageTexts.fileName), import it before."
            )
        }
    }

    /// Writes everything next to `folder` first, so a failed export leaves no half folder behind.
    func write(to folder: URL) throws {
        try check(folder)
        let fm = FileManager.default
        let partial = folder.deletingLastPathComponent().appendingPathComponent(".\(folder.lastPathComponent)-\(UUID().uuidString)")
        try fm.createDirectory(at: partial, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: partial) }

        for slot in slots {
            let directory = "\(slot.locale)/\(slot.type)"
            try fm.createDirectory(at: partial.appendingPathComponent(directory), withIntermediateDirectories: true)
            for (offset, file) in slot.files.enumerated() {
                let name = ScreenshotFileResolver.orderPrefixedFilename(
                    index: offset + 1, totalCount: slot.files.count, originalName: Self.meaningfulName(file), fileExtension: file.pathExtension
                )
                try fm.copyItem(at: file, to: partial.appendingPathComponent("\(directory)/\(name)"))
            }
        }
        try texts.data.write(to: partial.appendingPathComponent(ProductPageTexts.fileName))
        // `check` found it empty.
        if fm.fileExists(atPath: folder.path) { try fm.removeItem(at: folder) }
        try fm.moveItem(at: partial, to: folder)
    }

    /// `nil` for names that are only a number, which the order prefix replaces.
    private static func meaningfulName(_ file: URL) -> String? {
        let stem = file.deletingPathExtension().lastPathComponent
        return stem.allSatisfy(\.isNumber) ? nil : file.lastPathComponent
    }
}
