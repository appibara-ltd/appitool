import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// `usage.json` in a folder of prebuilt files: which app used which file, and when. `clean` reads it to remove old
/// files, or those of one app. Files are shared by all apps, so a file alone doesn't tell.
struct PrebuildUsage: Equatable, Sendable {
    static let fileName = "usage.json"

    /// Dates by app, by file name without extension.
    private(set) var files: [String: [String: Date]] = [:]

    func apps(of file: String) -> Set<String> { Set((files[file] ?? [:]).keys) }
    func lastUse(of file: String) -> Date? { files[file]?.values.max() }

    /// An unreadable file counts as empty: only `clean` depends on it.
    static func read(in folder: URL) -> PrebuildUsage {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(fileName)),
              let files = try? decoder.decode([String: [String: Date]].self, from: data)
        else { return PrebuildUsage() }
        return PrebuildUsage(files: files)
    }

    static func add(_ names: [String], app: String, date: Date = Date(), in folder: URL) throws {
        guard !names.isEmpty else { return }
        try update(in: folder) { usage in
            for name in names { usage.files[name, default: [:]][app] = date }
        }
    }

    /// Forgets an app, e.g. when everything of it is removed.
    static func remove(app: String, in folder: URL) throws {
        try update(in: folder) { usage in
            for name in usage.files.keys { usage.files[name]?[app] = nil }
        }
    }

    /// Changes the file while no other appitool does, and drops notes of files that are gone.
    static func update(in folder: URL, _ change: (inout PrebuildUsage) -> Void) throws {
        // The folder itself is locked, so no lock file is needed.
        let descriptor = open(folder.path, O_RDONLY)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        flock(descriptor, LOCK_EX)
        defer { flock(descriptor, LOCK_UN) }

        var usage = read(in: folder)
        change(&usage)
        usage.files = usage.files.filter { name, apps in
            !apps.isEmpty && FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(name).json").path)
        }
        let url = folder.appendingPathComponent(fileName)
        if usage.files.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(usage.files).write(to: url, options: .atomic)
    }
}
