# `appitool kokono`

Dispatches a push notification to a KokoNo webhook endpoint (`?token=<token>`), with optional end-to-end (E2E) encryption.

## End-to-End Encryption & Keypair Isolation

- When an E2E public key is resolved (Base64-encoded 32-byte Curve25519 / X25519 public key), `NotifyTask` encrypts both `title` and `message` using an ephemeral X25519 key pair + `HKDF-SHA256` (`salt: "kokono-salt-v1"`, `info: "kokono-info-v1"`) + `AES-256-GCM`.
- **Per-URL Keypair Isolation**: If `--url` is explicitly passed on the command line, `appitool kokono` will **not** fall back to `KOKONO_E2E_PUBLIC_KEY` from `.env`—you must also pass `--e2e` explicitly if you want encryption for that custom URL.

## Request Format

Requests are JSON by default. `--format protobuf` or `KOKONO_FORMAT=protobuf` sends protobuf instead. Both formats carry the same notification, encrypted or not, but not every address accepts protobuf:

| Address | JSON | Protobuf |
|:---|:---|:---|
| `https://kokono.me/notify?token=...` | Yes | No |
| `https://notify.kokono.me?token=...` | Yes | Yes |

- If `--url` is passed on the command line, `KOKONO_FORMAT` from `.env` is ignored, like the public key: also pass `--format protobuf` if that address accepts it.
- An address that does not accept protobuf makes the command fail with a message that says so.

## Length Limits

Titles longer than 100 and messages longer than 250 characters are truncated with `...`, also when they are encrypted. The limits count UTF-16 units like the KokoNo servers do, so most emoji count as two or more.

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

- KokoNo is plain text: values are inserted as they are.
- A known variable without a value (for example a [flow variable](/commands/flow#flow-variables) such as `{{duration}}` in a template shared with `flow`) becomes empty. An unknown name stays as written and a warning lists it.
- Without `-m`, `KOKONO_SUCCESS_MESSAGE` or `KOKONO_FAILURE_MESSAGE` (picked by `--status`) is the message, and without `--title`, `KOKONO_SUCCESS_TITLE` / `KOKONO_FAILURE_TITLE` is appended to `appitool`. These are the same variables `flow` uses ([Notification templates](/commands/flow#notification-templates)). Without `-m` and without the template, the command fails.

```bash
appitool kokono -m "{{version}} ({{build_number}}) from {{git_branch}} is out" -p ios
appitool kokono --title "Deploy {{env}}" -m "{{git_tag}} is live on {{env}}" --var env=staging
```
:::

## Synopsis

```bash
appitool kokono [-m <message>] [options]
```

## Options

| Option | Default / `.env` Fallback | Description |
|:---|:---|:---|
| `--title <title>` | `appitool` (+ `KOKONO_SUCCESS_TITLE` / `KOKONO_FAILURE_TITLE`) | Notification title, with [variables](#templates). |
| `-m, --message <message>` | `KOKONO_SUCCESS_MESSAGE` / `KOKONO_FAILURE_MESSAGE`; required if unset | Notification message body, with [variables](#templates). |
| `--status <status>` | `success` | `success` or `failure`: picks the `KOKONO_*` template and sets the `status` variable. |
| `-p, --platform <platform>` | — | `ios` or `android`: read the `version`, `build_number`, `bundle_id` … variables from the local project. |
| `-s, --scheme <scheme>` | `XCODE_SCHEME`, then the main scheme | Xcode scheme for `-p ios`. |
| `-c, --configuration <name>` | `XCODE_CONFIGURATION` | Xcode configuration for `-p ios`. |
| `--flavor <flavor>` | — | Android product flavor for `-p android`. |
| `--project-dir <path>` | Current directory | Project root for `-p` and the Git variables. |
| `--var <key=value>` | — | Template variable (repeatable); keys use letters, digits and `_`. |
| `--url <url>` | `KOKONO_URL` | KokoNo notification webhook URL (`https://kokono.me/notify?token=...`). |
| `--e2e <public-key>` | `KOKONO_E2E_PUBLIC_KEY` (when `--url` is omitted) | Base64 X25519 public key for E2E encryption. |
| `--format <format>` | `KOKONO_FORMAT` (when `--url` is omitted), then `json` | Request format: `json` or `protobuf`. See [Request Format](#request-format). |

## Examples

```bash
# Send plain notification using KOKONO_URL from .env
appitool kokono -m "Release v0.9.0 deployed to TestFlight."

# Send E2E encrypted notification with explicit title
appitool kokono --title "CI Alert" -m "Build #128 succeeded." --e2e "<base64_x25519_public_key>"

# Send protobuf instead of JSON
appitool kokono -m "Build #128 succeeded." --format protobuf --url "https://notify.kokono.me?token=<token>"
```
