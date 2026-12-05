# `appitool slack`

Sends a message to Slack using either an incoming webhook or a bot token. The bold title and message go in the top-level `text`; a colored attachment (green for `success` / red for `failure`) carries the status bar and footer.

## Formatting & Mentions

`--title` and `--message` are sent unescaped as Slack [mrkdwn](https://docs.slack.dev/messaging/formatting-message-text), so Slack's syntax is parsed and the text is used for mobile notifications:

| Syntax | Result |
|:---|:---|
| `*bold*`, `_italic_`, `~strike~`, `` `code` ``, `> quote` | Text styling |
| `<https://example.com\|label>` | Link with label |
| `<@U0123456789>` | User mention (notifies only members of the channel) |
| `<#C0123456789>` | Channel link |
| `<!here>`, `<!channel>`, `<!everyone>` | Special mentions |
| `<!subteam^S0123456789>` | User group mention |
| `<!date^1700000000^{date_short}\|fallback>` | Localized date |

Mentions use IDs, not display names. Write a literal `&`, `<`, or `>` as `&amp;`, `&lt;`, `&gt;`. In `flow` notifications, the default title and message are escaped and shown literally instead; [notification templates](/commands/flow#notification-templates) are sent as mrkdwn.

## Templates

::: v-pre
`--title` and `-m` may contain `{{name}}` variables (spaces inside the braces allowed):

| Variable | Value |
|:---|:---|
| `{{status}}` | `--status`: `success` or `failure` |
| `{{git_branch}}`, `{{git_commit}}`, `{{git_commit_message}}`, `{{git_tag}}` | Current branch, short commit hash, commit subject and latest tag reachable from `HEAD` (in `--project-dir`); empty outside a Git repository |
| `{{platform}}`, `{{version}}`, `{{build_number}}`, `{{bundle_id}}` | With `-p ios` / `-p android`: read from the local project like [`inspect`](/commands/inspect) (bundle ID, or applicationId / package name) |
| `{{scheme}}`, `{{configuration}}` | With `-p ios`: the Xcode scheme and configuration used |
| `{{flavor}}` | With `-p android`: `--flavor` |
| any name | `--var name=value` (repeatable); overrides a built-in variable of the same name |

- Variable values are escaped (`&`, `<`, `>`), so they are shown as written; the template itself is still mrkdwn, so mentions and links in it work.
- A known variable without a value (for example a [flow variable](/commands/flow#flow-variables) such as `{{duration}}` in a template shared with `flow`) becomes empty. An unknown name stays as written and a warning lists it.
- Without `-m`, `SLACK_SUCCESS_MESSAGE` or `SLACK_FAILURE_MESSAGE` (picked by `--status`) is the message, and without `--title`, `SLACK_SUCCESS_TITLE` / `SLACK_FAILURE_TITLE` is appended to `appitool`. These are the same variables `flow` uses ([Notification templates](/commands/flow#notification-templates)). Without `-m` and without the template, the command fails.

```bash
appitool slack -m "{{version}} ({{build_number}}) from {{git_branch}} is out" -p ios
appitool slack --title "Deploy {{env}}" -m "{{git_tag}} is live on {{env}}" --var env=staging
```
:::

## Delivery Modes

| Mode | Credentials | Channel | Threads |
|:---|:---|:---|:---|
| Incoming webhook | `--url` / `SLACK_URL` | Fixed by the webhook | No |
| Bot token (`chat.postMessage`) | `--token` / `SLACK_BOT_TOKEN` (`xoxb-…`, `chat:write` scope) | `--channel` / `SLACK_CHANNEL` (ID or name) | `--thread-ts` |

## Destination Resolution

1. `--url` and `--token` together is an error.
2. `--token` → bot token mode.
3. `--url` → webhook mode (never falls back to `SLACK_BOT_TOKEN`).
4. Otherwise `SLACK_BOT_TOKEN` (bot token mode) takes precedence over `SLACK_URL` (webhook mode).

In bot token mode a channel is required. `--channel` and `--thread-ts` are rejected in webhook mode. The bot must be a member of the channel (or have the `chat:write.public` scope for public channels). On success, the posted message's `ts` is printed so you can reply to it with `--thread-ts`.

## Synopsis

```bash
appitool slack [-m <message>] [options]
```

## Options

| Option | Default / `.env` Fallback | Description |
|:---|:---|:---|
| `--title <title>` | `appitool` (+ `SLACK_SUCCESS_TITLE` / `SLACK_FAILURE_TITLE`) | Bold first line of the message (mrkdwn, with [variables](#templates)). |
| `-m, --message <message>` | `SLACK_SUCCESS_MESSAGE` / `SLACK_FAILURE_MESSAGE`; required if unset | Message text (Slack mrkdwn, with [variables](#templates)). |
| `--status <status>` | `success` | Attachment color: `success` (green) or `failure` (red); also picks the `SLACK_*` template and sets the `status` variable. |
| `-p, --platform <platform>` | — | `ios` or `android`: read the `version`, `build_number`, `bundle_id` … variables from the local project. |
| `-s, --scheme <scheme>` | `XCODE_SCHEME`, then the main scheme | Xcode scheme for `-p ios`. |
| `-c, --configuration <name>` | `XCODE_CONFIGURATION` | Xcode configuration for `-p ios`. |
| `--flavor <flavor>` | — | Android product flavor for `-p android`. |
| `--project-dir <path>` | Current directory | Project root for `-p` and the Git variables. |
| `--var <key=value>` | — | Template variable (repeatable); keys use letters, digits and `_`. |
| `--url <url>` | `SLACK_URL` | Slack incoming webhook URL. |
| `--token <token>` | `SLACK_BOT_TOKEN` (when `--url` is omitted) | Slack bot token (`xoxb-…`). |
| `--channel <channel>` | `SLACK_CHANNEL` | Channel ID or name (bot token only). |
| `--thread-ts <ts>` | — | Parent message `ts` to reply in a thread (bot token only). |

## Examples

```bash
# Webhook, using SLACK_URL from .env
appitool slack -m "Release v1.2.0 deployed to TestFlight."

# Mention a user and the channel's active members
appitool slack -m "<!here> *v1.2.0* is live. Thanks <@U0123456789>!"

# Bot token to a specific channel
appitool slack --token "xoxb-…" --channel C0123456789 --title "CI" -m "Build #128 failed." --status failure

# Reply in a thread (ts printed by a previous bot token send)
appitool slack --channel C0123456789 --thread-ts 1700000000.000100 -m "Retry succeeded."
```
