import Foundation

/// Shell-style wildcard matching with the C library's `fnmatch(3)`: `*` matches any run of
/// characters (including `/`), `?` one character, `[…]` a set (`[!…]` negates it). Patterns
/// such as `*.swift`, `*/build/*` and `.compliance-ignore` entries use it.
///
/// A `[` with no closing `]` matches itself, the same on every platform (macOS `fnmatch` would
/// otherwise never match it).
///
/// - Parameter backslashEscapes: when true, `\` makes the next character literal (`\*`).
func globMatch(_ pattern: String, _ text: String, backslashEscapes: Bool = true) -> Bool {
    fnmatch(closingOpenBrackets(pattern, backslashEscapes: backslashEscapes), text, backslashEscapes ? 0 : FNM_NOESCAPE) == 0
}

/// The pattern with every `[` that starts no complete set rewritten as `[[]`, a set holding only `[`.
func closingOpenBrackets(_ pattern: String, backslashEscapes: Bool) -> String {
    let chars = Array(pattern)
    var out = ""
    var index = 0
    while index < chars.count {
        let char = chars[index]
        if backslashEscapes, char == "\\", index + 1 < chars.count {
            out.append(char)
            out.append(chars[index + 1])
            index += 2
            continue
        }
        guard char == "[" else {
            out.append(char)
            index += 1
            continue
        }
        // A set ends at the first `]` after its first member; `]` right after `[` or `[!` is a member.
        var end = index + 1
        if end < chars.count, chars[end] == "!" || chars[end] == "^" { end += 1 }
        if end < chars.count, chars[end] == "]" { end += 1 }
        while end < chars.count, chars[end] != "]" {
            if chars[end] == "[", end + 1 < chars.count, chars[end + 1] == ":" || chars[end + 1] == "." || chars[end + 1] == "=" {
                // A class such as `[:digit:]` inside the set: skip to its own closing `]`.
                let marker = chars[end + 1]
                var close = end + 2
                while close + 1 < chars.count, !(chars[close] == marker && chars[close + 1] == "]") { close += 1 }
                end = close + 2
                continue
            }
            end += 1
        }
        if end < chars.count {
            out.append(contentsOf: chars[index...end])
            index = end + 1
        } else {
            out.append("[[]")
            index += 1
        }
    }
    return out
}
