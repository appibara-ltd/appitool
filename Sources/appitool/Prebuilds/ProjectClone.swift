import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// A temporary copy of a project with its installed packages. On APFS, files take no space until they change.
struct ProjectClone {
    /// The folder that was copied: the project, or the workspace above it that holds its packages.
    let original: URL
    let folder: URL

    /// - Parameter skip: files and folders to leave out.
    init(of original: URL, to folder: URL, skip: [URL] = []) throws {
        self.original = original.resolvingSymlinksInPath()
        try Self.copy(self.original.path, to: folder.path, skip: Set(skip.map { $0.resolvingSymlinksInPath().path }))
        // Tools write the real path into files.
        self.folder = folder.resolvingSymlinksInPath()
    }

    /// Clones a folder at once, or its content one by one when something in it is left out.
    private static func copy(_ from: String, to: String, skip: Set<String>) throws {
        let fm = FileManager.default
        guard skip.contains(where: { $0.hasPrefix(from + "/") }) else {
            #if canImport(Darwin)
            if clonefile(from, to, UInt32(CLONE_NOFOLLOW)) == 0 { return }
            #endif
            // Another disk, or one that can't clone.
            try? fm.removeItem(atPath: to)
            return try fm.copyItem(atPath: from, toPath: to)
        }
        try fm.createDirectory(atPath: to, withIntermediateDirectories: true)
        for name in try fm.contentsOfDirectory(atPath: from) where !skip.contains("\(from)/\(name)") {
            try copy("\(from)/\(name)", to: "\(to)/\(name)", skip: skip)
        }
    }

    /// Where a file of the project is in the clone, or `nil` for one outside of it.
    func url(of file: URL) -> URL? {
        let path = file.resolvingSymlinksInPath().path
        if path == original.path { return folder }
        guard path.hasPrefix(original.path + "/") else { return nil }
        return folder.appendingPathComponent(String(path.dropFirst(original.path.count + 1)))
    }
}
