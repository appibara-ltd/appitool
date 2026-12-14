import Foundation
import Testing
@testable import Compliance

@Suite("Source search")
struct SourceSearchTests {
    @Test("word boundaries are simple: a dot or a parenthesis ends a word")
    func simpleWordBoundaries() {
        #expect(SourceSearch.matches(#/\bUIWebView\b/#, in: "let view = UIWebView.load(request)"))
        #expect(SourceSearch.matches(#/\bTODO\b/#, in: "x.TODO.y"))
        #expect(!SourceSearch.matches(#/\bUIWebView\b/#, in: "MyUIWebViewWrapper"))
    }

    @Test("matching steps over Unicode scalars, not whole grapheme clusters")
    func scalarSemantics() {
        // "e" followed by a combining acute accent is one Character but two scalars.
        #expect(SourceSearch.wholeMatch(#/e./#, "e\u{301}"))
        #expect(SourceSearch.matches(#/caf[^;]/#, in: "cafe\u{301}"))
    }

    @Test("ignoreCase folds Unicode letters")
    func caseFolding() {
        #expect(SourceSearch.matches(#/für kinder/#, in: "Spiele FÜR KINDER", ignoreCase: true))
        #expect(!SourceSearch.matches(#/für kinder/#, in: "Spiele FÜR KINDER"))
    }

    @Test("a run-time pattern matches like a literal, and an invalid one never matches")
    func dynamicPatterns() {
        let name = "OpenAI"
        #expect(SourceSearch.matches(SourceSearch.pattern(#""[^"]*\#(name)[^"]*""#), in: #"let label = "Powered by OpenAI""#))
        #expect(!SourceSearch.matches(SourceSearch.pattern("(unclosed"), in: "(unclosed"))
        #expect(SourceSearch.matches(SourceSearch.pattern(SourceSearch.escape("a.b")), in: "xa.by"))
        #expect(!SourceSearch.matches(SourceSearch.pattern(SourceSearch.escape("a.b")), in: "xaxby"))
    }

    @Test("matches, ranges, counts and capture groups")
    func textQueries() {
        #expect(SourceSearch.allMatches(#/[0-9]+/#, in: "a1b22c333") == ["1", "22", "333"])
        #expect(SourceSearch.matchCount(#/o/#, in: "foo boo") == 4)
        #expect(SourceSearch.firstMatch(#/v[0-9.]+/#, in: "app v1.2.3 build") == "v1.2.3")
        let groups = SourceSearch.groups(#/(\w+)=(\d+)?/#, in: "a=1 b=")
        #expect(groups == [["a", "1"], ["b", ""]])
        let line: Substring = "host 10.0.0.1 port"[...]
        let range = SourceSearch.firstMatchRange(#/[0-9]+(\.[0-9]+){3}/#, in: line)
        #expect(range.map { String(line[$0]) } == "10.0.0.1")
    }

    @Test("files are read line by line, with \\r\\n line endings split like \\n")
    func crlfLines() throws {
        let project = try TemporaryProject()
        try project.write("App.swift", "import UIKit\r\nlet a = UIWebView()\r\n// done\r\n")
        let files = project.index()
        #expect(files.lines("App.swift")?.count == 3)
        let hits = SourceSearch.hits(#/UIWebView/#, file: "App.swift", files: files)
        #expect(hits == [SourceSearch.Hit(file: "App.swift", line: 2, text: "let a = UIWebView()")])
        #expect(SourceSearch.lineCount(#/^\/\//#, file: "App.swift", files: files) == 1)
        #expect(SourceSearch.hits(#/UIWebView/#, file: "App.swift", files: files, invert: true).map(\.line) == [1, 3])
    }

    @Test("comments are stripped with Windows line endings kept as line breaks")
    func uncommentCRLF() {
        let source = "let a = 1 /* one\r\ntwo */\r\nlet b = \"// kept\""
        #expect(StaticInputs.uncomment(source) == "let a = 1 \n\r\nlet b = \"// kept\"")
    }

    @Test("lineSlices splits at \\n and \\r\\n and keeps empty lines")
    func lineSlices() {
        #expect("a\r\nb\n\nc".lineSlices() == ["a", "b", "", "c"])
        #expect("a\n".lineSlices() == ["a", ""])
    }

    @Test("codeLines strips comments and #if DEBUG blocks while preserving inline suppression line numbers")
    func codeLinesStripCommentsAndDebug() throws {
        let project = try TemporaryProject()
        let swift = """
        // let commented = UIWebView()
        /*
         let blockCommented = UIWebView()
         */
        #if DEBUG
        let debugOnly = UIWebView()
        #endif
        #if !DEBUG
        let releaseOnly = UIWebView() // compliance:ignore private-api
        #else
        let elseDebug = UIWebView()
        #endif
        let live = UIWebView()
        """
        try project.write("ios/App/Info.plist")
        try project.write("ios/App/App.swift", swift + "\n")
        let files = project.index()
        let codeHits = SourceSearch.hits(#/UIWebView/#, file: "ios/App/App.swift", files: files, codeOnly: true)
        #expect(codeHits.map(\.line) == [9, 13])

        // When only line 13 has an unsuppressed match, PrivateAPI flags line 13 and ignores comments/#if DEBUG.
        let liveOnly = try TemporaryProject()
        try liveOnly.write("ios/App/Info.plist")
        try liveOnly.write("ios/App/App.swift", swift.replacingOccurrences(of: "let releaseOnly = UIWebView()", with: "let releaseOnly = 1") + "\n")
        let finding = try #require(PrivateAPI().evaluate(liveOnly.context()).first)
        #expect(finding.severity == .fail)
        #expect(finding.line == 13)
        #expect(!finding.suppressed)

        // When only line 9 is present, raw inline suppression still suppresses the match.
        let suppressedOnly = try TemporaryProject()
        try suppressedOnly.write("ios/App/Info.plist")
        try suppressedOnly.write("ios/App/App.swift", swift.replacingOccurrences(of: "let live = UIWebView()", with: "let live = 1") + "\n")
        let suppressedFinding = try #require(PrivateAPI().evaluate(suppressedOnly.context()).first)
        #expect(suppressedFinding.line == 9)
        #expect(suppressedFinding.suppressed)
        #expect(suppressedFinding.suppressionReason == "inline")
    }

    @Test("stripDebugBlocks handles #ifdef, nested blocks, compound conditions and #elseif after !DEBUG")
    func stripDebugBlocksDirectives() {
        let text = """
        #if DEBUG
        a
        #ifdef X
        b
        #endif
        c
        #endif
        #ifdef DEBUG
        d
        #else
        e
        #endif
        #if DEBUG || STAGING
        f
        #endif
        #if(DEBUG)
        g
        #endif
        #if !DEBUG
        h
        #elseif X
        i
        #endif
        #ifndef DEBUG
        j
        #else
        k
        #endif
        #if defined(DEBUG) // debug
        l
        #endif
        live
        """
        let kept = FileIndex.stripDebugBlocks(text).split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        #expect(kept == ["e", "f", "h", "j", "live"])
        #expect(FileIndex.stripDebugBlocks(text).split(separator: "\n", omittingEmptySubsequences: false).count
            == text.split(separator: "\n", omittingEmptySubsequences: false).count)
    }

    @Test("codeLines leaves JavaScript and TypeScript as written")
    func codeLinesSkipsJavaScript() throws {
        let project = try TemporaryProject()
        try project.write("app/api.ts", "const url = `https://${host}/v1`;\n")
        #expect(project.index().codeLines("app/api.ts") == ["const url = `https://${host}/v1`;"])
    }
}
