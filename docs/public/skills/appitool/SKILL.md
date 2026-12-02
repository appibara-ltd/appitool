---
name: appitool
description: Use when a task involves the appitool CLI (alias aptl) - building, code signing (match), or releasing (flow) iOS and Android apps, or managing App Store Connect, Google Play Console, or Firebase resources such as apps, versions, profiles, certificates, devices, users, screenshots, store metadata, App Distribution, Auth, and Firestore.
---

# appitool

appitool is a Swift CLI for iOS and Android builds, code signing, and releases, and for App Store Connect, Google Play Console, and Firebase. `aptl` is a shorter name for the same binary.

## Before running a command

1. Run `appitool <command> [<subcommand> ...] -h`. The live help matches the installed version; trust it over memory and over these notes. `appitool --version` prints the version.
2. For details, fetch only the page you need:
   - Index of all pages: https://appitool.appibara.com/llms.txt
   - Everything in one file: https://appitool.appibara.com/llms-full.txt
   - One command: https://appitool.appibara.com/commands/<command> (overview, flow, build, check, match, apple, google, firebase, inspect, clean, notes, kokono, slack, self-update, verify, attestation, skills, status)
   - Environment variables and `.env`: https://appitool.appibara.com/guide/configuration

## Conventions

- Store commands are `<store> <resource> <action>`: `appitool apple users list`, `appitool google metadata upload`. There are no dashed actions such as `list-users`.
- Values are always options, never positional: `appitool apple metadata upload -f ./store/apple`, not `appitool apple metadata upload ./store/apple`.
- Single-letter options mean the same thing in every command: `-d` distribution, `-p` platform, `-b` bundle-id, `-t` type, `-s` scheme, `-c` configuration, `-l` limit, `-o` output, `-e` email, `-f` file, `-r` roles, `-m` message, `-n` name, `-g` google-key, `-k` keystore, `-w` where. Every other option is long-only, such as `--locale`, `--app-version`, `--package-name`, and `--dry-run`.
- Credentials and defaults come from environment variables or a `.env` file in the current directory, for example `APPLE_KEY_ID`, `APPLE_ISSUER_ID`, `APPLE_KEY`, `APPLE_BUNDLE_ID`, `GOOGLE_KEY`, `GOOGLE_PACKAGE_NAME`, and `MATCH_PASSWORD`. The configuration page lists them all.

## Safety

- When a state-changing command offers `--dry-run` (uploads, downloads, deletes, syncs), run it first, show the plan, and continue only if it matches what was asked.
- Never put secrets (keys, passwords, tokens) on the command line or in output. Use environment variables or `.env`.
- Destructive commands are skipped in CI mode (`--ci`, or detected from CI environment variables). Add `--no-ci` only when the user asked for that destructive action.
- When a command fails, read its error and hint and fix the cause instead of retrying the same command.
