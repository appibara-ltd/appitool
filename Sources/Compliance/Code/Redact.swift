import Foundation

/// Evidence quotes go into reports that leave the repository: a line of code can hold a password, a
/// token or a key. Anything that looks like one becomes "[credential]" before the report is written.
/// The patterns lean towards hiding: a quote that loses a harmless value still points at its line.
enum Redact {
    static let credential = "[credential]"
    static let maxQuote = 160

    /// At most 160 characters, cut with "…".
    static func clip(_ text: String) -> String {
        text.count > maxQuote ? String(text.prefix(maxQuote - 1)) + "…" : text
    }

    /// A quote for a report: redacted, then clipped.
    static func quote(_ text: String) -> String {
        clip(redact(text))
    }

    /// Each lower-case letter made case-blind (`[pP]`), so camelCase segments read as words.
    static func caseBlind(_ pattern: String) -> String {
        pattern.map { $0.isLowercase && $0.isLetter && $0.isASCII ? "[\($0)\($0.uppercased())]" : String($0) }.joined()
    }

    static var name: String {
        let words = caseBlind("passw(?:or)?d|passcode|pwd|secret|token|api[_-]?key|access[_-]?key|private[_-]?key|authorization|auth[_-]?key|auth")
        let tail = ["key", "keys", "id", "value", "val", "token", "secret", "string", "str", "hash", "raw", "encoded", "base64", "bytes", "data"]
            .map { word in "[_-]\(caseBlind(word))|\(word.prefix(1).uppercased())\(caseBlind(String(word.dropFirst())))" }
            .joined(separator: "|")
        // A credential name: an identifier holding one of the words, followed by nothing or by
        // credential segments only (secretKey, apiKeyId), never by another word (passwordHint, tokenizer).
        return #"(?<![\w$-])[\w$-]*?(?:"# + words + ")(?:" + tail + #")*(?![\w$])"#
    }

    /// UI copy, a template or an already hidden value is left as it is.
    static func keep(_ value: String) -> Bool {
        value.contains(credential) || value.contains("${") || value.contains(where: \.isWhitespace)
    }

    static func hasDigit(_ text: String) -> Bool { text.contains(where: \.isNumber) }

    nonisolated(unsafe) static let rules: [(NSRegularExpression, ([String?]) -> String)] = {
        let constant = { (_: [String?]) in credential }
        let ifDigit = { (groups: [String?]) in hasDigit(groups[0] ?? "") ? credential : groups[0] ?? "" }
        let quoted = { (groups: [String?]) -> String in
            let value = groups[3] ?? ""
            return keep(value) ? groups[0] ?? "" : "\(groups[1] ?? "")\(groups[2] ?? "")\(credential)\(groups[2] ?? "")"
        }
        let name = Self.name
        return [
            (SourceText.regex(#"-----BEGIN [A-Z ]*PRIVATE KEY-----.*"#), constant),
            (SourceText.regex(#"\b(Bearer|Basic)\s+[A-Za-z0-9\-._~+/]{8,}=*"#), { "\($0[1] ?? "") \(credential)" }),
            (SourceText.regex(#"\beyJ[\w-]{10,}\.[\w-]{10,}\.[\w-]*"#), constant),
            (SourceText.regex(#"\bsk-(?:proj-|ant-[a-z0-9]+-)?[A-Za-z0-9_-]{20,}"#), constant),
            (SourceText.regex(#"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#), constant),
            (SourceText.regex(#"\bAIza[0-9A-Za-z\-_]{35}\b"#), constant),
            (SourceText.regex(#"\bgh[pousr]_[A-Za-z0-9]{30,}\b"#), constant),
            (SourceText.regex(#"\bxox[abprs]-[A-Za-z0-9-]{10,}\b"#), constant),
            (SourceText.regex(#"\b[sr]k_live_[A-Za-z0-9]{16,}\b"#), constant),
            // Purchase and payment SDK keys in a bare literal: only a run with a digit in it.
            (SourceText.regex(#"\b(?:public_(?:live|test)|[psr]k_(?:live|test))_[A-Za-z0-9][A-Za-z0-9._-]{11,}"#), ifDigit),
            (SourceText.regex(#"\b(?:appl|goog)_[A-Za-z0-9]{20,}"#), ifDigit),
            // name = "value", name: 'value', name = @"value".
            (SourceText.regex("(" + name + #"["']?\s*[:=]\s*@?)(["'`])((?:\\.|(?!\2)[^\\])+)\2"#), quoted),
            // A fallback literal: name = process.env.X ?? "value".
            (SourceText.regex("(" + name + #"["']?\s*[:=][^"'`;\n]*?(?:\?\?|\|\|)\s*@?)(["'`])((?:\\.|(?!\2)[^\\])+)\2"#), quoted),
            // name=value in a URL or env line, when long enough to be a secret.
            (SourceText.regex("(" + name + #"=)[A-Za-z0-9\-._~+/%]{16,}"#), { "\($0[1] ?? "")\(credential)" }),
        ]
    }()

    static let longRun = SourceText.regex(#"[A-Za-z0-9+/_-]{32,}={0,2}"#)
    static let near = SourceText.regex("key|token|secret|passw", .caseInsensitive)

    /// Credential-like text replaced by "[credential]". Run it on a whole line before cutting a window.
    static func redact(_ text: String) -> String {
        var out = text
        for (regex, transform) in rules { out = SourceText.replace(regex, in: out, transform) }
        if SourceText.matches(near, out) {
            out = SourceText.replace(longRun, in: out) { groups in
                let run = groups[0] ?? ""
                return hasDigit(run) && run.contains(where: \.isLetter) ? credential : run
            }
        }
        return out
    }
}
