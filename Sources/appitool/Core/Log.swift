import Foundation

/// Centralized logging struct replacing standard `print` calls.
/// Can be invoked directly as `Log(...)` with identical semantics to `Swift.print`.
package struct Log: Sendable {
    package nonisolated(unsafe) static var depth: Int = 0

    /// Sends messages to standard error, so that a command with `--json` prints nothing but JSON on standard output.
    @TaskLocal package static var usesStandardError = false

    @discardableResult
    package init(_ items: Any..., separator: String = " ", terminator: String = "\n") {
        let output = items.map { "\($0)" }.joined(separator: separator)
        let indent = items.isEmpty ? "" : String(repeating: " ", count: max(0, Log.depth))
        Self.write("\(indent)\(output)", terminator: terminator)
    }

    @discardableResult
    package init() {
        Self.write("", terminator: "\n")
    }

    private static func write(_ text: String, terminator: String) {
        if usesStandardError {
            FileHandle.standardError.write(Data((text + terminator).utf8))
        } else {
            Swift.print(text, terminator: terminator)
        }
    }
}
