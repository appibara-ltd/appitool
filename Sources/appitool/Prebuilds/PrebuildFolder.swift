import Crypto
import Foundation

/// What is stored beside each prebuilt file. Without it, the file doesn't exist: it is written last.
struct PrebuildRecord: Codable, Equatable, Sendable {
    let name: String
    let version: String
    let inputs: [FingerprintInput]
    let createdAt: Date
    /// Of the `.zip`.
    let sha256: String
    let size: Int
    /// Only of a Swift package.
    var swiftPackage: SwiftPackageContent?

    var fileName: String {
        PrebuildUnit(name: name, version: version, inputs: inputs, skipReason: nil).fileName
    }
}

/// The prebuilt files of one platform: `~/.appitool/<platform>/prebuilds/`, shared by all projects.
struct PrebuildFolder: Sendable {
    let url: URL

    /// Why a library has no file, or `nil` when it has one.
    enum Status: Equatable, Sendable {
        case reused
        case missing(reason: String)
    }

    func status(of unit: PrebuildUnit, records: [PrebuildRecord]) -> Status {
        let base = url.appendingPathComponent(unit.fileName)
        let isComplete = ["zip", "json"].allSatisfy {
            FileManager.default.fileExists(atPath: base.appendingPathExtension($0).path)
        }
        if isComplete { return .reused }
        // A file for another configuration says nothing about what changed.
        func configuration(_ inputs: [FingerprintInput]) -> String? { inputs.first { $0.label == FingerprintInput.configuration }?.digest }
        let all = records.filter { $0.name == unit.name }
        let newest = all.filter { configuration($0.inputs) == configuration(unit.inputs) }.max { $0.createdAt < $1.createdAt }
        return .missing(reason: newest.map { Self.difference(from: $0, to: unit) }
            ?? (all.isEmpty ? "not compiled yet" : "not compiled for this configuration yet"))
    }

    func zip(_ fileName: String) -> URL { url.appendingPathComponent("\(fileName).zip") }
    private func json(_ fileName: String) -> URL { url.appendingPathComponent("\(fileName).json") }

    /// Moves a compiled library in. The first complete file stays, also when two builds make the same one.
    /// - Returns: `false` when there was one already.
    @discardableResult
    func store(_ file: URL, for unit: PrebuildUnit, swiftPackage: SwiftPackageContent? = nil, createdAt: Date = Date()) throws -> Bool {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: json(unit.fileName).path) || !fm.fileExists(atPath: zip(unit.fileName).path) else {
            return false
        }
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        // Under another name first, as it may come from another disk.
        let unfinished = url.appendingPathComponent("unfinished-\(UUID().uuidString).zip")
        defer { try? fm.removeItem(at: unfinished) }
        try fm.moveItem(at: file, to: unfinished)
        let (digest, size) = try Self.checksum(unfinished)
        try? fm.removeItem(at: zip(unit.fileName))
        try fm.moveItem(at: unfinished, to: zip(unit.fileName))
        let record = PrebuildRecord(
            name: unit.name, version: unit.version, inputs: unit.inputs, createdAt: createdAt, sha256: digest, size: size,
            swiftPackage: swiftPackage
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(record).write(to: json(unit.fileName), options: .atomic)
        return true
    }

    /// The libraries whose file is there and undamaged.
    func usable(_ units: [PrebuildUnit]) -> [PrebuildUnit] {
        let records = records()
        return units.filter { $0.skipReason == nil && status(of: $0, records: records) == .reused && verify($0.fileName) }
    }

    /// Those that have a file, without reading it. For a dry run, which changes nothing.
    func stored(_ units: [PrebuildUnit]) -> [PrebuildUnit] {
        let records = records()
        return units.filter { $0.skipReason == nil && status(of: $0, records: records) == .reused }
    }

    /// What a build takes, for its provenance.
    func dependencies(_ fileNames: [String]) throws -> [BuildProvenance.PrebuiltFile] {
        let digests = Dictionary(records().map { ($0.fileName, $0.sha256) }, uniquingKeysWith: { first, _ in first })
        return try fileNames.sorted().map { name in
            guard let digest = digests[name] else { throw CommandError("the prebuilt file \(name) was removed meanwhile") }
            return .init(name: zip(name).lastPathComponent, sha256: digest)
        }
    }

    /// Whether the file is the one that was stored. A damaged one is removed, so that it is compiled again.
    func verify(_ fileName: String) -> Bool {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: json(fileName)), let record = try? decoder.decode(PrebuildRecord.self, from: data),
           let (digest, size) = try? Self.checksum(zip(fileName)), digest == record.sha256, size == record.size {
            return true
        }
        remove(fileName)
        return false
    }

    /// The `.json` goes first: without it, the file doesn't exist.
    func remove(_ fileName: String) {
        try? FileManager.default.removeItem(at: json(fileName))
        try? FileManager.default.removeItem(at: zip(fileName))
    }

    static func checksum(_ file: URL) throws -> (sha256: String, size: Int) {
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        return (SHA256.hash(data: data).map { byte in (byte < 16 ? "0" : "") + String(byte, radix: 16) }.joined(), data.count)
    }

    /// Records of complete files. Unreadable ones are left out, as if the file weren't there.
    func records() -> [PrebuildRecord] {
        let files = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return files.filter { $0.pathExtension == "json" && $0.lastPathComponent != PrebuildUsage.fileName }.compactMap { file in
            guard let data = try? Data(contentsOf: file) else { return nil }
            return try? decoder.decode(PrebuildRecord.self, from: data)
        }
    }

    /// The first thing that differs, the library itself before what it is compiled with.
    static func difference(from record: PrebuildRecord, to unit: PrebuildUnit) -> String {
        if record.version != unit.version { return "its version changed: \(record.version) → \(unit.version)" }
        let old = Dictionary(record.inputs.map { ($0.label, $0) }, uniquingKeysWith: { first, _ in first })
        let new = Dictionary(unit.inputs.map { ($0.label, $0) }, uniquingKeysWith: { first, _ in first })
        if let own = new[unit.name], own.digest != old[unit.name]?.digest { return "its files or its patch changed" }
        for label in Set(old.keys).union(new.keys).sorted() {
            switch (old[label], new[label]) {
            case let (before?, after?) where before.digest != after.digest:
                if let from = before.version, let to = after.version, from != to {
                    return "\(label) changed: \(from) → \(to)"
                }
                return "\(label) changed"
            case (nil, _?): return "\(label) is new"
            case (_?, nil): return "\(label) is gone"
            default: continue
            }
        }
        return "appitool compiles it in a new way"
    }
}
