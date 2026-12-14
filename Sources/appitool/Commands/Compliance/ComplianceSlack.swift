import ArgumentParser
import Compliance
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The short Slack summary `compliance check --slack` posts: the verdict, the blocking findings with
/// their guideline, the checks that could not run and which rulebook was used. No report file is
/// attached or uploaded.
///
/// Every piece of text that comes from the scanned project or a rulebook is escaped, and the message
/// is sent with link parsing off, so that text cannot form a mention, a link or a channel name.
enum ComplianceSlack {
    /// When a finished run posts (`--slack-on`). A run that did not complete always posts.
    enum When: String, ExpressibleByArgument, CaseIterable, Sendable {
        case red
        case yellow
        case always

        func posts(_ verdict: Verdict) -> Bool {
            switch self {
            case .red: return verdict == .red
            case .yellow: return verdict != .green
            case .always: return true
            }
        }
    }

    /// Where the message goes: the bot token and channel, else the incoming webhook.
    enum Destination: Equatable, Sendable {
        case webhook(url: String)
        case bot(token: String, channel: String)
    }

    struct Message: Equatable, Sendable {
        var title: String
        var text: String
        var color: String
    }

    /// The most findings listed in each part; the rest are counted.
    static let maxListed = 10
    /// Longer finding messages are cut.
    static let maxMessageLength = 200

    static let green = "#2EB67D"
    static let yellow = "#ECB22E"
    static let red = "#E01E5A"

    /// `SLACK_BOT_TOKEN` with `SLACK_CHANNEL`, else `SLACK_URL`, the same settings `appitool slack` reads.
    static func destination(env: (String) -> String?) throws -> Destination {
        if let token = CLIValues.trimmedNonEmpty(env("SLACK_BOT_TOKEN")) {
            guard let channel = CLIValues.trimmedNonEmpty(env("SLACK_CHANNEL")) else {
                throw CommandError("--slack found SLACK_BOT_TOKEN but no SLACK_CHANNEL.", hint: "Set SLACK_CHANNEL in .env to the channel to post in.")
            }
            return .bot(token: token, channel: channel)
        }
        guard let url = CLIValues.trimmedNonEmpty(env("SLACK_URL")) else {
            throw CommandError("--slack needs a Slack destination.", hint: "Set SLACK_URL (an incoming webhook), or SLACK_BOT_TOKEN and SLACK_CHANNEL, in .env.")
        }
        return .webhook(url: url)
    }

    /// The summary of a finished run.
    static func message(_ report: Report, source: String) -> Message {
        let summary = report.summary
        var lines: [String] = [escape(source)]
        lines.append("\(summary.fail) \(plural(summary.fail, "failure")), \(summary.warn) \(plural(summary.warn, "warning")), \(summary.notAudited) not audited.")

        let failures = report.findings(.fail)
        if !failures.isEmpty {
            lines.append("")
            lines.append("*Blocking*")
            for finding in failures.prefix(maxListed) {
                lines.append("• \(code(finding.ruleID)) \(escape(firstLine(finding.message)))")
            }
            if failures.count > maxListed { lines.append("and \(failures.count - maxListed) more") }
        }

        var notRun: [String] = []
        for finding in report.findings(.skip) where !notRun.contains(finding.ruleID) {
            notRun.append(finding.ruleID)
        }
        if !notRun.isEmpty {
            let listed = notRun.prefix(maxListed).map(code).joined(separator: ", ")
            let more = notRun.count > maxListed ? " and \(notRun.count - maxListed) more" : ""
            lines.append("")
            lines.append("*Could not run:* \(listed)\(more)")
        }

        if let knowledge = report.knowledge, knowledge.wasGiven {
            lines.append("")
            lines += knowledge.lines.map(escape)
        }

        let color: String
        switch report.verdict {
        case .red: color = red
        case .yellow: color = yellow
        case .green: color = green
        }
        return Message(title: "App Store compliance: \(report.verdict.rawValue)", text: lines.joined(separator: "\n"), color: color)
    }

    /// The message for a run that stopped before it had a verdict.
    static func incomplete(_ error: Error, source: String) -> Message {
        let reason = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        return Message(
            title: "App Store compliance: did not complete",
            text: "\(escape(source))\nThe check stopped before it had a verdict: \(escape(firstLine(reason)))",
            color: red
        )
    }

    /// Posts `message`. Text in it is already escaped.
    static func post(_ message: Message, to destination: Destination, urlSession: URLSession = HTTPDefaults.urlSession) async throws {
        let status: NotifyTask.Status = message.color == green ? .success : .failure
        switch destination {
        case .webhook(let url):
            try await NotifyTask().run(.init(
                provider: .slack, status: status, title: message.title, message: message.text,
                slackUrl: url, footer: "appitool compliance", slackRawText: true,
                slackColor: message.color, slackNoLinks: true, urlSession: urlSession
            ))
        case .bot(let token, let channel):
            try await NotifyTask().postSlackMessage(.init(
                provider: .slack, status: status, title: message.title, message: message.text,
                slackToken: token, slackChannel: channel, footer: "appitool compliance", slackRawText: true,
                slackColor: message.color, slackNoLinks: true, urlSession: urlSession
            ))
        }
    }

    /// Outside text made literal: `&`, `<` and `>` escaped, so `<@U…>`, `<!here>` and `<url|text>`
    /// cannot form; control characters become spaces.
    static func escape(_ text: String) -> String {
        let flat = String(text.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : Character($0) })
        return NotifyTask.slackEscaped(flat)
    }

    /// An id in a code span; a backtick inside it would end the span, so it is replaced.
    static func code(_ text: String) -> String {
        "`" + escape(text).replacingOccurrences(of: "`", with: "'") + "`"
    }

    static func firstLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return line.count > maxMessageLength ? String(line.prefix(maxMessageLength - 1)) + "…" : line
    }

    static func plural(_ count: Int, _ word: String) -> String {
        count == 1 ? word : word + "s"
    }
}
