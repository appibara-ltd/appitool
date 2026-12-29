# `appitool kokono`

Dispatches a push notification to a KokoNo connection, with optional end-to-end (E2E) encryption.

## Connection

| Way | Option | `.env` | Sent to |
|:---|:---|:---|:---|
| Token | `--token` | `KOKONO_TOKEN` | `https://notify.kokono.me` |
| URL | `--url` | `KOKONO_URL` | The address in the URL, for example `https://kokono.me/notify?token=<token>` |

The token is the part after `?token=` in the URL of your connection.

1. `--url` and `--token` together is an error.
2. `--token` or `--url` replaces the connection from `.env`.
3. Otherwise `KOKONO_TOKEN` takes precedence over `KOKONO_URL`.

`flow` follows the same rules with `--kokono-token` and `--kokono-url`.

## End-to-End Encryption & Keypair Isolation

- When an E2E public key is resolved (Base64-encoded 32-byte Curve25519 / X25519 public key), `NotifyTask` encrypts both `title` and `message` using an ephemeral X25519 key pair + `HKDF-SHA256` (`salt: "kokono-salt-v1"`, `info: "kokono-info-v1"`) + `AES-256-GCM`.
- **Per-Connection Keypair Isolation**: If `--url` or `--token` is explicitly passed on the command line, `appitool kokono` will **not** fall back to `KOKONO_E2E_PUBLIC_KEY` from `.env`—you must also pass `--e2e` explicitly if you want encryption for that connection.

## Request Format

Requests are protobuf by default. `--format json` or `KOKONO_FORMAT=json` sends JSON instead. KokoNo accepts both, and both carry the same notification, encrypted or not.

- If `--url` or `--token` is passed on the command line, `KOKONO_FORMAT` from `.env` is ignored, like the public key: also pass `--format json` if you want it for that connection.
- A server that does not accept protobuf makes the command fail with a message that says so. Use `--format json` for it.

## Photos

`--image` adds one photo to the notification: a JPEG, PNG, WebP or GIF file, or an `https` link to one. The KokoNo server downloads the link, or your machine if you use E2E encryption.

- Files are converted to WebP with a longest side of at most 2048 pixels, or 1024 if the photo would still be larger than 3 MB. This also removes the location and other details of the original. Transparent areas become white.
- GIFs and animated WebP files are sent as they are, to keep the animation, and may have up to 3 MB. So may linked photos without E2E encryption, which are not converted either.
- The owner of the connection needs **KokoNo Pro**, and the devices need version 2.0.0 of the KokoNo app or later. Older versions show only the text.
- With an E2E public key, the photo is encrypted on your machine with a new key (AES-256-GCM), and that key is encrypted like the title. A link is downloaded on your machine, then converted and encrypted like a file, so the server sees neither the photo nor the link. If the download fails, nothing is sent.
- Requests with a photo are sent as `multipart/form-data`, whatever `--format` is.
- If the server cannot use the photo, for example without KokoNo Pro, it sends only the text. The command then prints the reason as a warning and still succeeds.

## Critical Alerts

`--critical` marks the notification as critical: it makes a sound even when the device is silent.

- Each user decides in the KokoNo app, for each connection, whether it may do that. Without that permission, or with a version of the app that does not support critical alerts, it is a normal notification.
- The owner of the connection needs **KokoNo Pro**. Without it, the notification is sent as a normal one. The command then prints a warning and still succeeds.
- It works with both formats, `--e2e` and `--image`. With E2E encryption, the server sees that a notification is critical, but not what it says.

## Length Limits

Titles longer than 100 and messages longer than 2,048 characters are truncated with `...`, also when they are encrypted. The limits count UTF-16 units like the KokoNo servers do, so most emoji count as two or more.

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
| `--token <token>` | `KOKONO_TOKEN` (when `--url` is omitted) | Token of a KokoNo connection, instead of its URL. See [Connection](#connection). |
| `--e2e <public-key>` | `KOKONO_E2E_PUBLIC_KEY` (when `--url` and `--token` are omitted) | Base64 X25519 public key for E2E encryption. |
| `--format <format>` | `KOKONO_FORMAT` (when `--url` and `--token` are omitted), then `protobuf` | Request format: `protobuf` or `json`. See [Request Format](#request-format). |
| `--image <path-or-link>` | — | One photo: a JPEG, PNG, WebP or GIF file, or an `https` link to one. Files are converted to a small WebP. Needs KokoNo Pro. See [Photos](#photos). |
| `--critical` | — | Critical alert: makes a sound even on a silent device, if its owner allows that. Needs KokoNo Pro. See [Critical Alerts](#critical-alerts). |

## Examples

```bash
# Send plain notification using KOKONO_TOKEN or KOKONO_URL from .env
appitool kokono -m "Release v0.9.0 deployed to TestFlight."

# Send E2E encrypted notification with explicit title
appitool kokono --title "CI Alert" -m "Build #128 succeeded." --e2e "<base64_x25519_public_key>"

# Send JSON instead of protobuf
appitool kokono -m "Build #128 succeeded." --format json

# Send a photo
appitool kokono -m "UI test failed." --status failure --image ./screenshot.png

# Send a critical alert
appitool kokono -m "Production is down." --status failure --critical
```
