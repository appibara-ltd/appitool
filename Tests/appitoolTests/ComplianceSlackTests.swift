import Compliance
import Foundation
import Testing
@testable import appitool

@Suite("Compliance Slack summary")
struct ComplianceSlackTests {
    static func report(_ findings: [Finding]) -> Report {
        Report(findings: findings, version: "test")
    }

    @Test("--slack-on decides which verdicts post; red is the default")
    func whenToPost() throws {
        #expect(ComplianceSlack.When.red.posts(.red))
        #expect(!ComplianceSlack.When.red.posts(.yellow))
        #expect(ComplianceSlack.When.yellow.posts(.yellow))
        #expect(!ComplianceSlack.When.yellow.posts(.green))
        #expect(ComplianceSlack.When.always.posts(.green))

        let command = try #require(try appitool.parseAsRoot(["compliance", "check", "--slack", "--slack-on", "yellow"]) as? ComplianceCheckCommand)
        #expect(command.slack)
        #expect(command.slackOn == .yellow)
        let plain = try #require(try appitool.parseAsRoot(["compliance", "check"]) as? ComplianceCheckCommand)
        #expect(!plain.slack)
        #expect(plain.slackOn == nil)
    }

    @Test("the bot token and channel win over the webhook; neither is an error")
    func destination() throws {
        let both = ["SLACK_BOT_TOKEN": "xoxb-1", "SLACK_CHANNEL": "C1", "SLACK_URL": "https://hooks.slack.test/x"]
        #expect(try ComplianceSlack.destination(env: { both[$0] }) == .bot(token: "xoxb-1", channel: "C1"))
        let webhook = ["SLACK_URL": "https://hooks.slack.test/x"]
        #expect(try ComplianceSlack.destination(env: { webhook[$0] }) == .webhook(url: "https://hooks.slack.test/x"))
        #expect(throws: CommandError.self) { try ComplianceSlack.destination(env: { ["SLACK_BOT_TOKEN": "xoxb-1"][$0] }) }
        #expect(throws: CommandError.self) { try ComplianceSlack.destination(env: { _ in nil }) }
    }

    @Test("the summary lists the verdict, the blocking findings with their guideline and the checks that could not run")
    func summaryText() {
        let report = Self.report([
            Finding(ruleID: "private-api", severity: .fail, message: "2.5.1 Private API — _setBackgroundStyle\nmore detail"),
            Finding(ruleID: "att-usage", severity: .warn, message: "5.1.2 Tracking text"),
            Finding(ruleID: "runtime-not-audited", severity: .skip, message: "— The app was not run"),
            Finding(ruleID: "runtime-not-audited", severity: .skip, message: "— again"),
        ])
        let message = ComplianceSlack.message(report, source: "/work/app")
        #expect(message.title == "App Store compliance: RED")
        #expect(message.color == ComplianceSlack.red)
        #expect(message.text == """
        /work/app
        1 failure, 1 warning, 2 not audited.

        *Blocking*
        • `private-api` 2.5.1 Private API — _setBackgroundStyle

        *Could not run:* `runtime-not-audited`
        """)
    }

    @Test("over ten blocking findings, the rest are counted")
    func capsBlocking() {
        let report = Self.report((0..<12).map { Finding(ruleID: "rule-\($0)", severity: .fail, message: "1.1 Finding \($0)") })
        let text = ComplianceSlack.message(report, source: "app").text
        #expect(text.contains("• `rule-9`"))
        #expect(!text.contains("• `rule-10`"))
        #expect(text.contains("and 2 more"))
    }

    @Test("outside text cannot form mentions, links or code-span breaks")
    func escaping() {
        #expect(ComplianceSlack.escape("<!here> <@U1> <https://x.test|click> a & b") == "&lt;!here&gt; &lt;@U1&gt; &lt;https://x.test|click&gt; a &amp; b")
        #expect(ComplianceSlack.escape("line\none\ttab") == "line one tab")
        #expect(ComplianceSlack.code("a`b<c>") == "`a'b&lt;c&gt;`")
        let report = Self.report([Finding(ruleID: "custom", severity: .fail, message: "1.1 Contact <!channel> at <mailto:x@y.test|me>")])
        let text = ComplianceSlack.message(report, source: "<@U2>").text
        #expect(!text.contains("<"))
        #expect(!text.contains(">"))
    }

    @Test("a run that did not complete says why, escaped")
    func incomplete() {
        let message = ComplianceSlack.incomplete(CommandError("Clone of <!here> failed"), source: "repo")
        #expect(message.title == "App Store compliance: did not complete")
        #expect(message.text == "repo\nThe check stopped before it had a verdict: Clone of &lt;!here&gt; failed")
        #expect(message.color == ComplianceSlack.red)
    }

    @Test("the post goes out with link parsing off and the verdict's color, and sends no file")
    func posts() async throws {
        let router = StubRouter()
            .on("POST", "hooks.slack.test", .ok())
            .on("POST", "slack.com/api/chat.postMessage", .ok(#"{"ok": true, "ts": "1.2"}"#))
        let message = ComplianceSlack.Message(title: "App Store compliance: YELLOW", text: "app", color: ComplianceSlack.yellow)
        try await DefaultNetworkStub.with(router) { _ in
            try await ComplianceSlack.post(message, to: .webhook(url: "https://hooks.slack.test/services/T/B/X"))
            try await ComplianceSlack.post(message, to: .bot(token: "xoxb-1", channel: "C1"))
        }
        #expect(router.log.requests.count == 2)
        let webhook = router.log.requests[0].json()
        #expect(webhook["text"] as? String == "*App Store compliance: YELLOW*\napp")
        #expect(webhook["parse"] as? String == "none")
        #expect(webhook["unfurl_links"] as? Bool == false)
        let attachment = try #require((webhook["attachments"] as? [[String: Any]])?.first)
        #expect(attachment["color"] as? String == ComplianceSlack.yellow)
        #expect(attachment["footer"] as? String == "appitool compliance")
        #expect(webhook["files"] == nil)
        let bot = router.log.requests[1].json()
        #expect(bot["channel"] as? String == "C1")
        #expect(bot["parse"] as? String == "none")
    }
}
