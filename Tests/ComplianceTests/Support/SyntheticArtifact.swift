import Foundation
@testable import Compliance

/// Byte building for synthetic Mach-O files, signatures and ZIPs.
struct Bytes {
    var data = Data()

    mutating func u8(_ value: UInt8) { data.append(value) }
    mutating func u16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    mutating func u32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    mutating func u64(_ value: UInt64) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    mutating func u32be(_ value: UInt32) { withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) } }
    mutating func u64be(_ value: UInt64) { withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) } }
    mutating func bytes(_ value: Data) { data.append(value) }
    mutating func string(_ value: String) { data.append(contentsOf: Array(value.utf8)) }
    mutating func pad(to alignment: Int) {
        while data.count % alignment != 0 { data.append(0) }
    }
}

/// Builds small but structurally real arm64 Mach-O executables, optionally with an ad-hoc
/// code signature (CodeDirectory with page and special-slot hashes, requirements, entitlements).
enum SyntheticMachO {
    struct Signing {
        var identifier = "com.example.app"
        var infoPlist: Data?
        var codeResources: Data?
        var entitlements: [String: Any]?
        var teamID: String?
        /// A requirements set (`RequirementEncoder.designatedSet`); nil writes an empty set.
        var requirements: Data?
        /// Signs the final CodeDirectory into a CMS blob; nil makes an ad-hoc signature.
        var cms: ((Data) -> Data)?
    }

    static let pageSize = 4096

    static func build(
        cpu: UInt32 = 0x0100_000C,
        dylibs: [String] = ["/usr/lib/libSystem.B.dylib"],
        weakDylibs: [String] = [],
        undefined: [String] = [],
        strings: [String] = [],
        cStrings: [String] = [],
        objcMethodNames: [String] = [],
        objcClassNames: [String] = [],
        signing: Signing? = nil
    ) -> Data {
        // Pass 1 sizes the signature; pass 2 hashes the final bytes into a signature of the same size.
        guard let signing else {
            return layout(
                cpu: cpu, dylibs: dylibs, weakDylibs: weakDylibs, undefined: undefined, strings: strings,
                cStrings: cStrings, objcMethodNames: objcMethodNames, objcClassNames: objcClassNames, signature: nil
            ).data
        }
        // The LC_CODE_SIGNATURE command itself changes the size, so probe with a zero one first.
        let probe = layout(
            cpu: cpu, dylibs: dylibs, weakDylibs: weakDylibs, undefined: undefined, strings: strings,
            cStrings: cStrings, objcMethodNames: objcMethodNames, objcClassNames: objcClassNames, signature: (0, 0)
        )
        let codeLimit = probe.data.count
        // CMS signatures vary in length by a few bytes, so reserve room and zero-pad, as codesign does.
        let reserved = superblob(code: probe.data, codeLimit: codeLimit, signing: signing, hashPages: false).count + 512
        let sized = layout(
            cpu: cpu, dylibs: dylibs, weakDylibs: weakDylibs, undefined: undefined, strings: strings,
            cStrings: cStrings, objcMethodNames: objcMethodNames, objcClassNames: objcClassNames, signature: (codeLimit, reserved)
        )
        precondition(sized.data.count == codeLimit)
        let blob = superblob(code: sized.data, codeLimit: codeLimit, signing: signing, hashPages: true)
        precondition(blob.count <= reserved)
        return sized.data + blob + Data(count: reserved - blob.count)
    }

    private static func layout(
        cpu: UInt32,
        dylibs: [String],
        weakDylibs: [String],
        undefined: [String],
        strings: [String],
        cStrings: [String],
        objcMethodNames: [String],
        objcClassNames: [String],
        signature: (offset: Int, size: Int)?
    ) -> Bytes {
        var commands = Bytes()
        var count: UInt32 = 0
        for (path, command) in dylibs.map({ ($0, UInt32(0xC)) }) + weakDylibs.map({ ($0, UInt32(0x8000_0018)) }) {
            var name = Bytes()
            name.string(path)
            name.u8(0)
            name.pad(to: 8)
            commands.u32(command)
            commands.u32(UInt32(24 + name.data.count))
            commands.u32(24)
            commands.u32(2)
            commands.u32(0x0001_0203)  // current 1.2.3
            commands.u32(0x0001_0000)  // compatibility 1.0.0
            commands.bytes(name.data)
            count += 1
        }
        let symtabCommandAt = commands.data.count
        commands.u32(0x2); commands.u32(24); commands.u32(0); commands.u32(0); commands.u32(0); commands.u32(0)
        count += 1

        var textSections: [(name: String, payload: Data)] = []
        func sectionPayload(_ items: [String]) -> Data {
            var bytes = Bytes()
            for item in items { bytes.string(item); bytes.u8(0) }
            return bytes.data
        }
        if !cStrings.isEmpty { textSections.append(("__cstring", sectionPayload(cStrings))) }
        if !objcMethodNames.isEmpty { textSections.append(("__objc_methname", sectionPayload(objcMethodNames))) }
        if !objcClassNames.isEmpty { textSections.append(("__objc_classname", sectionPayload(objcClassNames))) }

        var segmentCommandAt: Int?
        if !textSections.isEmpty {
            segmentCommandAt = commands.data.count
            let cmdSize = UInt32(72 + textSections.count * 80)
            commands.u32(0x19); commands.u32(cmdSize)
            var segName = Data("__TEXT".utf8)
            segName.append(Data(count: max(0, 16 - segName.count)))
            commands.bytes(segName)
            commands.u64(0x1_0000_0000); commands.u64(0)  // vmaddr, vmsize (patched)
            commands.u64(0); commands.u64(0)              // fileoff, filesize (patched)
            commands.u32(5); commands.u32(5)              // maxprot, initprot
            commands.u32(UInt32(textSections.count)); commands.u32(0)
            for (secName, _) in textSections {
                var nameBytes = Data(secName.utf8)
                nameBytes.append(Data(count: max(0, 16 - nameBytes.count)))
                commands.bytes(nameBytes.prefix(16))
                commands.bytes(segName)
                commands.u64(0); commands.u64(0)          // addr, size (patched)
                commands.u32(0); commands.u32(0)          // offset (patched), align
                commands.u32(0); commands.u32(0)          // reloff, nreloc
                commands.u32(2); commands.u32(0); commands.u32(0); commands.u32(0)
            }
            count += 1
        }
        if let signature {
            commands.u32(0x1D); commands.u32(16); commands.u32(UInt32(signature.offset)); commands.u32(UInt32(signature.size))
            count += 1
        }

        var file = Bytes()
        file.u32(0xFEED_FACF)
        file.u32(cpu)
        file.u32(0)
        file.u32(2)  // MH_EXECUTE
        file.u32(count)
        file.u32(UInt32(commands.data.count))
        file.u32(0)
        file.u32(0)
        let commandsAt = file.data.count
        file.bytes(commands.data)
        file.pad(to: 16)

        // Symbol table: undefined externals.
        var table = Bytes()
        table.u8(0)
        var offsets: [UInt32] = []
        for name in undefined {
            offsets.append(UInt32(table.data.count))
            table.string(name)
            table.u8(0)
        }
        let symoff = file.data.count
        for offset in offsets {
            file.u32(offset); file.u8(0x01); file.u8(0); file.u16(0); file.u64(0)
        }
        let stroff = file.data.count
        file.bytes(table.data)
        for text in strings {
            file.string(text)
            file.u8(0)
        }
        file.pad(to: 16)

        var placedSections: [(offset: Int, size: Int)] = []
        for (_, payload) in textSections {
            let offset = file.data.count
            file.bytes(payload)
            placedSections.append((offset, payload.count))
            file.pad(to: 16)
        }

        // Patch LC_SYMTAB and LC_SEGMENT_64.
        var patched = file.data
        let at = commandsAt + symtabCommandAt
        func put(_ value: UInt32, _ offset: Int) {
            withUnsafeBytes(of: value.littleEndian) { patched.replaceSubrange(offset..<offset + 4, with: $0) }
        }
        func put64(_ value: UInt64, _ offset: Int) {
            withUnsafeBytes(of: value.littleEndian) { patched.replaceSubrange(offset..<offset + 8, with: $0) }
        }
        put(UInt32(symoff), at + 8)
        put(UInt32(offsets.count), at + 12)
        put(UInt32(stroff), at + 16)
        put(UInt32(table.data.count), at + 20)
        if let segAt = segmentCommandAt {
            let segCmd = commandsAt + segAt
            put64(UInt64(patched.count), segCmd + 32)
            put64(UInt64(patched.count), segCmd + 48)
            for (index, placed) in placedSections.enumerated() {
                let sec = segCmd + 72 + index * 80
                put64(0x1_0000_0000 + UInt64(placed.offset), sec + 32)
                put64(UInt64(placed.size), sec + 40)
                put(UInt32(placed.offset), sec + 48)
            }
        }
        return Bytes(data: patched)
    }

    static func sha256(_ data: Data) -> Data { CodeSignature.digest(data, type: 2) }

    static func entitlementsBlob(_ entitlements: [String: Any]) -> Data {
        let xml = (try? PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0)) ?? Data()
        var blob = Bytes()
        blob.u32be(0xFADE_7171)
        blob.u32be(UInt32(8 + xml.count))
        blob.bytes(xml)
        return blob.data
    }

    static func superblob(code: Data, codeLimit: Int, signing: Signing, hashPages: Bool) -> Data {
        var requirements = Bytes()
        if let set = signing.requirements {
            requirements.bytes(set)
        } else {
            requirements.u32be(0xFADE_0C01); requirements.u32be(12); requirements.u32be(0)
        }
        let entitlements = signing.entitlements.map(entitlementsBlob)

        let hashSize = 32
        let specialCount = 5
        let pages = (codeLimit + pageSize - 1) / pageSize
        var identifier = Bytes()
        identifier.string(signing.identifier); identifier.u8(0)
        var team = Bytes()
        if let teamID = signing.teamID { team.string(teamID); team.u8(0) }
        let headerSize = 88
        let identOffset = headerSize
        let teamOffset = signing.teamID == nil ? 0 : identOffset + identifier.data.count
        let hashOffset = identOffset + identifier.data.count + team.data.count + specialCount * hashSize
        let length = hashOffset + pages * hashSize

        let zero = Data(count: hashSize)
        var special: [Int: Data] = [:]
        special[1] = signing.infoPlist.map(sha256) ?? zero
        special[2] = sha256(requirements.data)
        special[3] = signing.codeResources.map(sha256) ?? zero
        special[5] = entitlements.map(sha256) ?? zero

        var directory = Bytes()
        directory.u32be(0xFADE_0C02)
        directory.u32be(UInt32(length))
        directory.u32be(0x20400)
        directory.u32be(0x2)  // adhoc
        directory.u32be(UInt32(hashOffset))
        directory.u32be(UInt32(identOffset))
        directory.u32be(UInt32(specialCount))
        directory.u32be(UInt32(pages))
        directory.u32be(UInt32(codeLimit))
        directory.u8(UInt8(hashSize)); directory.u8(2); directory.u8(0); directory.u8(12)
        directory.u32be(0)  // spare2
        directory.u32be(0)  // scatter
        directory.u32be(UInt32(teamOffset))
        directory.u32be(0)  // spare3
        directory.u64be(0)  // codeLimit64
        directory.u64be(0); directory.u64be(UInt64(codeLimit)); directory.u64be(1)  // exec segment
        precondition(directory.data.count == headerSize)
        directory.bytes(identifier.data)
        directory.bytes(team.data)
        for slot in stride(from: specialCount, through: 1, by: -1) {
            directory.bytes(special[slot] ?? zero)
        }
        for page in 0..<pages {
            let start = page * pageSize
            let end = min(start + pageSize, codeLimit)
            directory.bytes(hashPages ? sha256(code.subdata(in: start..<end)) : zero)
        }

        var cms = Bytes()
        let signed = signing.cms.map { $0(directory.data) } ?? Data()
        cms.u32be(0xFADE_0B01); cms.u32be(UInt32(8 + signed.count)); cms.bytes(signed)

        var blobs: [(UInt32, Data)] = [(0, directory.data), (2, requirements.data)]
        if let entitlements { blobs.append((5, entitlements)) }
        blobs.append((0x10000, cms.data))
        var superblob = Bytes()
        let headerLength = 12 + blobs.count * 8
        let total = headerLength + blobs.reduce(0) { $0 + $1.1.count }
        superblob.u32be(0xFADE_0CC0)
        superblob.u32be(UInt32(total))
        superblob.u32be(UInt32(blobs.count))
        var offset = headerLength
        for (type, blob) in blobs {
            superblob.u32be(type)
            superblob.u32be(UInt32(offset))
            offset += blob.count
        }
        for (_, blob) in blobs { superblob.bytes(blob) }
        return superblob.data
    }

    /// A fat file around thin slices.
    static func fat(_ slices: [(cpu: UInt32, data: Data)]) -> Data {
        var file = Bytes()
        file.u32be(0xCAFE_BABE)
        file.u32be(UInt32(slices.count))
        var offset = 4096
        var placed: [(Int, Data)] = []
        for slice in slices {
            file.u32be(slice.cpu); file.u32be(0); file.u32be(UInt32(offset)); file.u32be(UInt32(slice.data.count)); file.u32be(12)
            placed.append((offset, slice.data))
            offset += (slice.data.count + 4095) / 4096 * 4096
        }
        var data = file.data
        for (at, slice) in placed {
            if data.count < at { data.append(Data(count: at - data.count)) }
            data.append(slice)
        }
        return data
    }
}

/// Writes `.app`, `.appex` and `.framework` bundles: Info.plist, files, a `CodeResources`
/// seal and a signed (or unsigned) executable.
enum SyntheticBundle {
    struct Spec {
        var executable = "App"
        var info: [String: Any] = [:]
        var files: [String: Data] = [:]
        var dylibs: [String] = ["/usr/lib/libSystem.B.dylib"]
        var undefined: [String] = []
        var strings: [String] = []
        var cStrings: [String] = []
        var objcMethodNames: [String] = []
        var objcClassNames: [String] = []
        var entitlements: [String: Any]? = [:]
        var signed = true
        /// Written as `embedded.mobileprovision`, CMS-signed when `profileCMS` is set.
        var profile: [String: Any]?
        var profileCMS: ((Data) -> Data)?
        /// The designated requirement to embed; nil embeds none.
        var requirement: Requirement?
        /// Signs with a CMS signature; nil signs ad hoc.
        var cms: ((Data) -> Data)?
    }

    static func plistData(_ value: Any) -> Data {
        (try? PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)) ?? Data()
    }

    @discardableResult
    static func write(_ spec: Spec, at bundle: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: bundle, withIntermediateDirectories: true)
        var info = spec.info
        info["CFBundleExecutable"] = info["CFBundleExecutable"] ?? spec.executable
        let infoData = plistData(info)
        try infoData.write(to: bundle.appendingPathComponent("Info.plist"))
        for (path, data) in spec.files {
            let url = bundle.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        if let profile = spec.profile {
            let xml = plistData(profile)
            let data: Data
            if let profileCMS = spec.profileCMS {
                data = profileCMS(xml)
            } else {
                var wrapped = Data([0x30, 0x80, 0x06, 0x09])
                wrapped.append(xml)
                wrapped.append(Data([0x00, 0x00, 0xA0, 0x82]))
                data = wrapped
            }
            try data.write(to: bundle.appendingPathComponent("embedded.mobileprovision"))
        }

        var signing: SyntheticMachO.Signing?
        if spec.signed {
            let resources = seal(bundle, executable: spec.executable)
            let directory = bundle.appendingPathComponent("_CodeSignature")
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try resources.write(to: directory.appendingPathComponent("CodeResources"))
            signing = SyntheticMachO.Signing(
                identifier: (info["CFBundleIdentifier"] as? String) ?? "com.example.app",
                infoPlist: infoData,
                codeResources: resources,
                entitlements: spec.entitlements,
                requirements: spec.requirement.map(RequirementEncoder.designatedSet),
                cms: spec.cms
            )
        }
        let binary = SyntheticMachO.build(
            dylibs: spec.dylibs,
            undefined: spec.undefined,
            strings: spec.strings,
            cStrings: spec.cStrings,
            objcMethodNames: spec.objcMethodNames,
            objcClassNames: spec.objcClassNames,
            signing: signing
        )
        try binary.write(to: bundle.appendingPathComponent(spec.executable))
        return bundle
    }

    /// `CodeResources` over every file except Info.plist, the executable and `_CodeSignature/`.
    static func seal(_ bundle: URL, executable: String) -> Data {
        var files: [String: Any] = [:]
        let paths = (FileManager.default.subpaths(atPath: bundle.path) ?? []).sorted()
        for path in paths {
            if path == "Info.plist" || path == executable || path == "_CodeSignature" || path.hasPrefix("_CodeSignature/") { continue }
            var isDirectory: ObjCBool = false
            let url = bundle.appendingPathComponent(path)
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue,
                  let data = try? Data(contentsOf: url) else { continue }
            files[path] = ["hash2": SyntheticMachO.sha256(data)]
        }
        let rules: [String: Any] = [
            "^.*": true,
            "^Info\\.plist$": ["omit": true, "weight": 20.0] as [String: Any],
            "^(.*/)?\\.DS_Store$": ["omit": true, "weight": 2000.0] as [String: Any],
        ]
        return plistData(["files": [String: Any](), "files2": files, "rules": rules, "rules2": rules])
    }
}

/// A minimal ZIP writer (stored entries, or entries whose deflated bytes are supplied).
enum SyntheticZip {
    struct Entry {
        var name: String
        var data: Data = Data()
        /// Raw deflate bytes for `data`; nil stores it.
        var deflated: Data?
        var flags: UInt16 = 0
        var crcOverride: UInt32?
    }

    static func build(_ entries: [Entry]) -> Data {
        var file = Bytes()
        var central = Bytes()
        for entry in entries {
            let offset = UInt32(file.data.count)
            let payload = entry.deflated ?? entry.data
            let method: UInt16 = entry.deflated == nil ? 0 : 8
            let crc = entry.crcOverride ?? CRC32.checksum(entry.data)
            let name = Data(entry.name.utf8)
            file.u32(0x0403_4B50); file.u16(20); file.u16(entry.flags); file.u16(method); file.u16(0); file.u16(0)
            file.u32(crc); file.u32(UInt32(payload.count)); file.u32(UInt32(entry.data.count))
            file.u16(UInt16(name.count)); file.u16(0)
            file.bytes(name)
            file.bytes(payload)

            central.u32(0x0201_4B50); central.u16(0x031E); central.u16(20); central.u16(entry.flags); central.u16(method)
            central.u16(0); central.u16(0); central.u32(crc); central.u32(UInt32(payload.count)); central.u32(UInt32(entry.data.count))
            central.u16(UInt16(name.count)); central.u16(0); central.u16(0); central.u16(0); central.u16(0)
            central.u32(entry.name.hasSuffix("/") ? 0o40755 << 16 : 0o100644 << 16)
            central.u32(offset)
            central.bytes(name)
        }
        let centralOffset = file.data.count
        file.bytes(central.data)
        file.u32(0x0605_4B50); file.u16(0); file.u16(0)
        file.u16(UInt16(entries.count)); file.u16(UInt16(entries.count))
        file.u32(UInt32(central.data.count)); file.u32(UInt32(centralOffset)); file.u16(0)
        return file.data
    }

    /// Every file below `directory`, as entries named `prefix + relative path`.
    static func entries(of directory: URL, prefix: String) -> [Entry] {
        let paths = (FileManager.default.subpaths(atPath: directory.path) ?? []).sorted()
        return paths.compactMap { path in
            var isDirectory: ObjCBool = false
            let url = directory.appendingPathComponent(path)
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return nil }
            if isDirectory.boolValue { return Entry(name: prefix + path + "/") }
            return Entry(name: prefix + path, data: (try? Data(contentsOf: url)) ?? Data())
        }
    }

    /// 520 bytes of "hello hello hello deflate\n" and their raw deflate stream.
    static let deflateSample = Data(String(repeating: "hello hello hello deflate\n", count: 20).utf8)
    static let deflateSampleCompressed = Data([
        0xCB, 0x48, 0xCD, 0xC9, 0xC9, 0x57, 0xC8, 0x40, 0x22, 0x53, 0x52, 0xD3, 0x72, 0x12, 0x4B, 0x52,
        0xB9, 0x32, 0x46, 0x65, 0x46, 0x90, 0x0C, 0x00,
    ])
}
