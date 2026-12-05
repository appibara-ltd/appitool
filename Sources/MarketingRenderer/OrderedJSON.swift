#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// Pretty-prints an Encodable with keys in a fixed, human-friendly order (keys not in
/// the order list follow alphabetically) and numbers in their shortest form (1.08, not
/// 1.0800000000000001). JSONEncoder alone gives either random or alphabetical order.
enum OrderedJSON {
    /// `keyOrder` applies everywhere; `overrides` replaces it inside objects stored under a given key.
    static func encode<T: Encodable>(_ value: T, keyOrder: [String], overrides: [String: [String]] = [:]) throws -> Data {
        #if os(WASI)
        // No JSONSerialization in FoundationEssentials: sorted keys instead of the documented order.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value) + Data("\n".utf8)
        #else
        let data = try JSONEncoder().encode(value)
        let object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        var output = ""
        try write(object, indent: 0, keyOrder: keyOrder, overrides: overrides, into: &output)
        return Data((output + "\n").utf8)
        #endif
    }

    #if !os(WASI)

    private static func write(_ value: Any, indent: Int, keyOrder: [String], overrides: [String: [String]], into output: inout String) throws {
        let pad = String(repeating: "  ", count: indent)
        let innerPad = String(repeating: "  ", count: indent + 1)
        switch value {
        case let dictionary as [String: Any]:
            guard !dictionary.isEmpty else { output += "{}"; return }
            let keys = dictionary.keys.sorted { a, b in
                let ia = keyOrder.firstIndex(of: a) ?? Int.max, ib = keyOrder.firstIndex(of: b) ?? Int.max
                return ia != ib ? ia < ib : a < b
            }
            output += "{\n"
            for (index, key) in keys.enumerated() {
                output += innerPad + (try scalar(key)) + ": "
                let childOrder = overrides[key] ?? keyOrder
                try write(dictionary[key]!, indent: indent + 1, keyOrder: childOrder, overrides: overrides, into: &output)
                output += index < keys.count - 1 ? ",\n" : "\n"
            }
            output += pad + "}"
        case let array as [Any]:
            guard !array.isEmpty else { output += "[]"; return }
            output += "[\n"
            for (index, element) in array.enumerated() {
                output += innerPad
                try write(element, indent: indent + 1, keyOrder: keyOrder, overrides: overrides, into: &output)
                output += index < array.count - 1 ? ",\n" : "\n"
            }
            output += pad + "]"
        default:
            output += try scalar(value)
        }
    }

    private static func scalar(_ value: Any) throws -> String {
        if let number = value as? NSNumber, !isBoolean(number) {
            let double = number.doubleValue
            if double.isFinite && double == double.rounded() && abs(double) < 1e15 {
                return String(Int64(double))
            }
            return "\(double)" // Swift prints the shortest round-tripping form
        }
        let data = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    /// JSON `true`/`false` arrive as NSNumber too; they are the ones stored as a C `char`
    /// (parsed numbers never are). Works on Apple platforms and Linux alike.
    private static func isBoolean(_ number: NSNumber) -> Bool {
        String(cString: number.objCType) == "c"
    }
#endif
}
