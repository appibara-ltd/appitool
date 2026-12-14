import Foundation

/// The app's Info.plist as the build will produce it: the parsed Info.plist file plus the
/// target's `INFOPLIST_KEY_*` build settings, which Xcode writes into the built plist (modern
/// SwiftUI templates keep purpose strings, the ATT text and `ITSAppUsesNonExemptEncryption`
/// there, often with no Info.plist file at all). A key in the file wins over a build setting.
///
/// The file is parsed as a property list (XML, binary or OpenStep), so a key and its value may
/// sit on one line or many.
public struct EffectiveInfoPlist: @unchecked Sendable {
    /// Every key and its value; build-setting values are strings (`YES`/`NO` stay as written).
    public let values: [String: Any]
    /// The Info.plist file the values came from, root-relative as the layout prints it; empty when none was read.
    public let file: String
    /// Keys that came only from build settings.
    public let buildSettingKeys: Set<String>

    public init(values: [String: Any], file: String, buildSettingKeys: Set<String>) {
        self.values = values
        self.file = file
        self.buildSettingKeys = buildSettingKeys
    }

    /// Reads the layout's Info.plist (when it is a property list dictionary) and merges in the
    /// target's `INFOPLIST_KEY_*` build settings.
    public static func load(files: FileIndex, layout: Layout) -> EffectiveInfoPlist {
        var values: [String: Any] = [:]
        var file = ""
        if files.isFile(layout.infoPlist), let data = files.rawData(layout.infoPlist),
           let parsed = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any] {
            values = parsed
            file = layout.infoPlist
        }
        var fromSettings = Set<String>()
        for (key, value) in layout.infoPlistBuildSettings where values[key] == nil {
            values[key] = value
            fromSettings.insert(key)
        }
        return EffectiveInfoPlist(values: values, file: file, buildSettingKeys: fromSettings)
    }

    /// True when an Info.plist file was read or the target sets any `INFOPLIST_KEY_*`.
    public var isAvailable: Bool { !file.isEmpty || !buildSettingKeys.isEmpty }

    public func has(_ key: String) -> Bool { values[key] != nil }

    /// A string value (a number or Boolean is not a string).
    public func string(_ key: String) -> String? { values[key] as? String }

    /// A Boolean value: `<true/>`/`<false/>`, or `YES`/`NO`/`true`/`false` as a build setting writes it.
    public func bool(_ key: String) -> Bool? {
        guard let value = values[key] else { return nil }
        if let string = value as? String {
            switch string.lowercased() {
            case "yes", "true", "1": return true
            case "no", "false", "0": return false
            default: return nil
            }
        }
        if PlistValue.kind(value) == .bool, let bool = value as? Bool { return bool }
        return nil
    }

    /// The string elements of an array value; a build setting is split at spaces, as Xcode does.
    public func strings(_ key: String) -> [String] {
        if let array = values[key] as? [Any] { return array.compactMap { $0 as? String } }
        if let string = values[key] as? String {
            return string.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        }
        return []
    }

    /// `NS…UsageDescription` keys with their string values, sorted by key.
    public var purposeStrings: [(key: String, value: String)] {
        values.keys
            .filter { $0.hasPrefix("NS") && $0.hasSuffix("UsageDescription") }
            .sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
            .map { ($0, (values[$0] as? String) ?? "") }
    }

    /// A dictionary value.
    public func dictionary(_ key: String) -> [String: Any]? { values[key] as? [String: Any] }
}

extension ScanContext {
    /// The app's Info.plist file merged with its `INFOPLIST_KEY_*` build settings.
    var effectiveInfoPlist: EffectiveInfoPlist { EffectiveInfoPlist.load(files: files, layout: layout) }

    /// True when the app's Info.plist (file or `INFOPLIST_KEY_*` build setting) declares `key`.
    func infoPlistDeclares(_ key: String) -> Bool { effectiveInfoPlist.has(key) }
}
