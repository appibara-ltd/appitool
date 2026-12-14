import Foundation
import Testing
@testable import Compliance

@Suite("Long lists in finding messages")
struct ListShorteningTests {
    static func value(_ text: String) -> RemoteConfigDefaults.Value {
        RemoteConfigDefaults.Value(key: "debug.allowedDebugUserIds", value: text, path: "defaults.json", line: 1,
                                   items: RemoteConfigDefaults.items(text))
    }

    @Test("a list value keeps every item, read before the value is clipped")
    func readsItems() {
        #expect(RemoteConfigDefaults.items(#"["a","b"]"#) == ["a", "b"])
        #expect(RemoteConfigDefaults.items("[1, 2.5]") == ["1", "2.5"])
        #expect(RemoteConfigDefaults.items(#"[{"a": 1}]"#) == nil)
        #expect(RemoteConfigDefaults.items("true") == nil)
        #expect(RemoteConfigDefaults.items("[broken") == nil)
    }

    @Test("a message shows the first three items and counts the rest; the full list goes to lists")
    func shortens() {
        let ids = (1...26).map { "user\($0)" }
        let long = Self.value("[" + ids.map { "\"\($0)\"" }.joined(separator: ",") + "]")
        #expect(CodeChecker.shown(long) == #"debug.allowedDebugUserIds = ["user1", "user2", "user3"] and 23 more"#)
        #expect(CodeChecker.fullLists([long]) == ["debug.allowedDebugUserIds": ids])

        let short = Self.value(#"["a","b","c"]"#)
        #expect(CodeChecker.shown(short) == #"debug.allowedDebugUserIds = ["a","b","c"]"#)
        #expect(CodeChecker.fullLists([short]).isEmpty)

        let wide = Self.value(#"["0123456789012345678901234567890", "b", "c", "d"]"#)
        #expect(CodeChecker.shown(wide) == #"debug.allowedDebugUserIds = ["01234567890123456789012…", "b", "c"] and 1 more"#)
    }

    @Test("the JSON record carries the full lists; a finding without any has no lists member")
    func jsonLists() {
        var finding = Finding(ruleID: "debug-menu-in-prod", severity: .warn, message: "2.3.1 Debug tools")
        #expect(!JSONEnvelope.record(finding).serialized().contains("\"lists\""))
        finding.lists = ["k": ["a", "b", "c", "d"]]
        #expect(JSONEnvelope.record(finding).serialized(pretty: false).contains(#""lists":{"k":["a","b","c","d"]}"#))
    }
}
