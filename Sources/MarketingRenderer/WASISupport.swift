#if os(WASI)
// WebAssembly builds use FoundationEssentials (no ICU, tens of MB smaller), which lacks
// these Foundation members. They behave like Foundation's for the way this module uses them.
import FoundationEssentials

/// The two character sets `trimmingCharacters(in:)` is called with.
enum TrimmedCharacters {
    /// Spaces and tabs (Foundation's `.whitespaces`).
    case whitespaces
    /// Spaces, tabs and line breaks (Foundation's `.whitespacesAndNewlines`).
    case whitespacesAndNewlines

    func contains(_ scalar: Unicode.Scalar) -> Bool {
        switch self {
        case .whitespaces: return scalar == "\t" || scalar.properties.generalCategory == .spaceSeparator
        case .whitespacesAndNewlines: return scalar.properties.isWhitespace
        }
    }
}

extension StringProtocol {
    func trimmingCharacters(in set: TrimmedCharacters) -> String {
        let scalars = unicodeScalars
        guard let first = scalars.firstIndex(where: { !set.contains($0) }),
              let last = scalars.lastIndex(where: { !set.contains($0) })
        else { return "" }
        var trimmed = String.UnicodeScalarView()
        trimmed.append(contentsOf: scalars[first...last])
        return String(trimmed)
    }
}

extension Error {
    var localizedDescription: String { String(describing: self) }
}

/// WASI (wasip1) has no threads, so locking is a no-op.
final class NSLock: @unchecked Sendable {
    func lock() {}
    func unlock() {}
}
#endif
