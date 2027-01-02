<p align="center">
  <img src="banner.png" alt="appitool" width="100%" />
</p>

A unified CLI and release orchestration engine for Apple App Store Connect, Apple Developer Portal, Google Play Console, Firebase (App Distribution, Authentication, Cloud Firestore), and Git-backed code signing.

[![Swift](https://img.shields.io/badge/Swift-6.4-orange.svg?style=flat)](https://swift.org)
[![Platform](https://img.shields.io/badge/Platform-macOS%2026%2B%20%7C%20Linux-blue.svg?style=flat)](https://apple.com)
[![License](https://img.shields.io/badge/License-MIT-green.svg?style=flat)](LICENSE)
[![Docs](https://img.shields.io/badge/Docs-appitool.appibara.com-0891b2.svg?style=flat)](https://appitool.appibara.com/)
[![codecov](https://codecov.io/gh/appibara-ltd/appitool/graph/badge.svg?token=Y70RV2TEC9)](https://codecov.io/gh/appibara-ltd/appitool)

**One binary, zero dependencies:** no Ruby, no Bundler, no gems, no Node.js or Python. Download one native binary; it only calls the tools your platform already has (Xcode, your project's Gradle wrapper, `git`).

Full documentation: **[appitool.appibara.com](https://appitool.appibara.com/)** (also as [`llms.txt`](https://appitool.appibara.com/llms.txt) for AI agents).

---

## Features

- **Release pipeline (`flow`):** a 7-stage pipeline (`setup` ➔ `prebuild` ➔ `build` ➔ `postbuild` ➔ `prerelease` ➔ `release` ➔ `postrelease`) for iOS and Android, with automatic build number increments, optional `--app-version` / `--build-number` overrides, and a check that stops App Store releases of an already released version.
- **Distribution:** TestFlight / App Store Connect, the Google Play internal track, and Firebase App Distribution.
- **Git-backed code signing (`match`):** encrypted sync of iOS certificates and profiles and Android keystores through a private Git repository (Fastlane Match V1/V2 compatible), plus Android keystore creation without `keytool`.
- **Store and Firebase management:** App Store Connect apps, versions, identifiers, capabilities, profiles, certificates, devices, users, invitations, store assets, custom product pages, and listing metadata; Google Play store assets, listing text, users, and invitations; Firebase apps, App Distribution releases and groups, Auth users, and Cloud Firestore.
- **Build provenance:** `flow --attest` signs SLSA provenance for the built artifact with Sigstore (keyless in GitHub Actions, or with your own key), and `attestation verify` checks it.
- **Marketing images (`marketing`):** renders store screenshots with headlines (styled spans: mixed fonts, sizes, weights, colors, opacity), tags, laurels, phone frames, drop shadows, color emoji, and right-to-left text from a layout JSON and a content JSON, one at a time or in batches straight into the store upload folders, with the same output on macOS and Linux.
- **Notifications:** Slack (webhook or bot token) and KokoNo, with optional end-to-end encryption.
- **Release notes:** categorized Markdown notes from Git conventional commits.
- **Self-update:** `self-update` upgrades the binary in place after SHA256 and build provenance checks (sigstore-swift, cross-checked with `gh` when installed).
- **Dry runs:** `--dry-run` shows what would happen without building or changing remote state.
- **CI guard (`--ci` / `--no-ci`):** in CI (`CI`, `GITHUB_ACTIONS`, `GITLAB_CI`, ...), destructive commands (`* delete`, `* prune`, `devices disable`, `invitations cancel`, `users revoke`, `match ios nuke/prune`, `match reencrypt`) are skipped as a no-op with exit code `0`.
- **Agent skill:** `skills install` adds a short `SKILL.md` so coding agents (Claude Code, Codex, Cursor, ...) use appitool correctly.

---

## Installation

### Quick install (macOS Apple Silicon, Linux x86_64 / arm64)

```bash
curl -fsSL https://raw.githubusercontent.com/appibara-ltd/appitool/main/install.sh | bash
```

The installer puts the binary in `/usr/local/bin` (or `~/.local/bin` when that is not writable), adds an `aptl` symlink next to it, and makes sure it is on your `$PATH`.

> **GitHub API rate limits:** in CI or on shared networks, pass `GITHUB_TOKEN` (or `GH_TOKEN`):
> ```bash
> curl -fsSL https://raw.githubusercontent.com/appibara-ltd/appitool/main/install.sh | GITHUB_TOKEN=$(gh auth token) bash
> ```

Check the installation:

```bash
appitool --version
```

### GitHub Actions

Use [`appibara-ltd/setup-appitool`](https://github.com/appibara-ltd/setup-appitool) on macOS Apple Silicon or Linux (`x86_64`, `arm64`) runners. It checks the SHA256 checksum and build provenance on every run and adds `appitool` and `aptl` to `PATH`:

```yaml
- uses: appibara-ltd/setup-appitool@v1
  with:
    version: latest   # pin a release for reproducible builds
    cache-spm: true   # optional: cache Swift package checkouts between runs

- run: appitool flow ios -d appstore
```

### Build from source

Requirements: Swift 6.4+ (macOS 26+ or Linux).

```bash
git clone https://github.com/appibara-ltd/appitool.git
cd appitool
swift build -c release && strip .build/release/appitool
ln -sf "$(pwd)/.build/release/appitool" /usr/local/bin/appitool
```

### Updating

```bash
appitool self-update --check   # only check for a newer release
appitool self-update           # upgrade to the latest release
appitool self-update --force   # reinstall the latest release

# Verify the build provenance of a release archive you downloaded yourself
appitool attestation verify -f appitool-darwin-arm64.tar.gz
```

---

## Configuration

Options are resolved in this order:

1. Command-line options (e.g. `-b, --bundle-id`, `-d, --distribution`)
2. Environment variables
3. A `.env` file in the current directory

Start from the template:

```bash
cp .env.example .env
```

The most used variables:

```ini
# Apple App Store Connect
APPLE_KEY_ID=2X9R4HXF34
APPLE_ISSUER_ID=57246542-96fe-1a63-e053-0824d011072a
APPLE_KEY=./AuthKey_2X9R4HXF34.p8

# Google Play / Firebase service account
GOOGLE_KEY=./service-account.json

# Firebase App Distribution (adhoc)
FIREBASE_IOS_APP_ID=1:1234567890:ios:abcdef1234567890
FIREBASE_ANDROID_APP_ID=1:1234567890:android:abcdef1234567890

# Match code signing
MATCH_GIT_URL=git@github.com:example/certificates.git
MATCH_PASSWORD=your_match_password

# Notifications
SLACK_URL=https://hooks.slack.com/services/...
KOKONO_TOKEN=...   # or KOKONO_URL=https://kokono.me/notify?token=...
KOKONO_E2E_PUBLIC_KEY=your_optional_public_key
# KOKONO_FORMAT=json   # default: protobuf
```

Every variable is listed in [`.env.example`](.env.example) and the [configuration guide](https://appitool.appibara.com/guide/configuration).

---

## Commands

Run `appitool -h` or `appitool <command> [<subcommand> ...] -h` for the live options of your installed version. Full reference: [Command overview](https://appitool.appibara.com/commands/overview).

| Command | Subcommands / resources | Description |
|:---|:---|:---|
| `flow` | `ios`, `android` | Runs the 7-stage release pipeline. |
| `build` | `ios`, `android` | Builds iOS (`.xcarchive` / `.ipa`) and Android (`.aab` / `.apk`) artifacts. |
| `check` | `ios`, `android` | Shows app info and the latest build number from App Store Connect, Google Play, or Firebase. |
| `compliance` | `check`, `review` | Checks an iOS project or built app against the App Store Review Guidelines before you submit it. |
| `match` | `ios`, `android`, `reencrypt` | Syncs, prunes, nukes, or adds Git-encrypted certificates, profiles, and keystores, creates Android keystores, and changes the repository password. |
| `apple` | `apps`, `versions`, `identifiers`, `capabilities`, `profiles`, `certificates`, `devices`, `users`, `invitations`, `assets`, `product-pages`, `metadata`, `categories` | Manages App Store Connect and the Developer Portal. |
| `google` | `apps`, `signing-certs`, `users`, `invitations`, `assets`, `metadata`, `locales`, `product-pages` | Manages Google Play Console apps, signing certificates, users, invitations, store assets, and listing text, and prepares custom store listings. |
| `firebase` | `apps`, `fingerprints`, `releases`, `groups`, `users`, `firestore` | Manages Firebase apps, App Distribution, Auth users, and Cloud Firestore. |
| `inspect` | — | Shows local iOS and Android identifiers, versions, build numbers, and flavors (`--json` available). |
| `prebuilds` | `check`, `build` | Compiles the Swift packages of an iOS app and the native libraries of a React Native app once and reuses them in later builds. |
| `fonts` | — | Shows the names inside font files (family, style, PostScript name, React Native `fontFamily`), flags fonts Apple designs and, with `apple-fonts.yaml`, shows where iOS, macOS and tvOS offer each font (`--json` available). |
| `marketing` | `render`, `batch`, `schema`, `template`, `validate` | Renders store marketing images from a layout JSON and a content JSON, one at a time or as a batch (slides × locales × sizes, with own slides per size). |
| `clean` | — | Removes cached builds, Xcode DerivedData, downloaded store assets, and prebuilt libraries under `~/.appitool`. |
| `notes` | — | Generates release notes from Git conventional commits. |
| `slack` | — | Sends a Slack message through a webhook or a bot token. |
| `kokono` | — | Sends a KokoNo push notification (optionally E2E encrypted, with a photo, a link, Markdown, a tag for updates, or as a critical alert). |
| `self-update` | — | Updates the appitool binary. |
| `attestation` | `sign`, `verify`, `keys create` | Signs any file with your key, verifies attestations, and creates signing keys. |
| `skills` | `install` | Installs the appitool agent skill. |

Store commands follow `appitool <store> <resource> <action>`, e.g. `appitool apple users list`. Values are always options, never positional (e.g. `appitool firebase firestore get --path users/alice`). `-d, --distribution` takes `appstore`, `adhoc`, or `development`.

### `flow`

```bash
# iOS to TestFlight / App Store Connect
appitool flow ios -d appstore

# Android to Firebase App Distribution
appitool flow android -d adhoc

# Set the version and build number yourself
appitool flow ios -d appstore --app-version 1.2.0 --build-number 42

# Show what would happen without building or uploading
appitool flow ios --dry-run
```

| Stage | Name | What it does |
|:---:|:---|:---|
| 1 | `setup` | Reads the project, resolves the bundle ID / package name, syncs signing assets, fetches the latest store build number, and (with `-d appstore`) checks the version was not already released. |
| 2 | `prebuild` | Sets the next build number (`max(store, project) + 1`, or `--build-number`) and prepares signing. |
| 3 | `build` | Runs `xcodebuild` or Gradle and records the artifacts. |
| 4 | `postbuild` | Checks the artifact and, with `--attest`, signs its build provenance. |
| 5 | `prerelease` | Generates store release notes from Git history (or `--release-notes`). |
| 6 | `release` | Uploads to App Store Connect / TestFlight, the Google Play internal track, or Firebase App Distribution. |
| 7 | `postrelease` | Pushes the release tag and sends Slack / KokoNo notifications. |

See [Flow architecture](https://appitool.appibara.com/guide/flow-architecture) for details.

### `check` / `build`

```bash
appitool check ios -d appstore -b com.example.app
appitool check android -d appstore --package-name com.example.app
appitool build ios -d appstore
appitool build android -d appstore --package-name com.example.app
```

### `match`

```bash
appitool match ios -t appstore
appitool match ios -t adhoc --readonly --identifiers "com.example.app,com.example.app.widget"
appitool match ios prune --all
appitool match ios nuke -t development
appitool match android                           # download the stored keystore
appitool match android -k ./release.keystore     # add an existing keystore
appitool match android create --common-name "Example Ltd" -o ./release.keystore
appitool match reencrypt --new-password "new_secret"  # change the repository password
```

See [Code signing (Match)](https://appitool.appibara.com/guide/code-signing-match).

### `apple` / `google` / `firebase`

```bash
appitool apple apps list -b com.example.app
appitool apple builds update -b com.example.app --release-notes "Faster start"
appitool apple assets upload -b com.example.app --locale en-US -t iphone-67 -f ./screenshots/ios/en-US/
appitool apple product-pages create -b com.example.app -n "Winter" --deep-link "myapp://winter"
appitool apple assets upload -b com.example.app --product-page "Winter" --replace -f ./store/apple
appitool google assets upload --package-name com.example.app --locale en-US -t phone -f ./screenshots/android/en-US/
appitool google releases update --package-name com.example.app --track internal --release-notes "Faster start"
appitool google product-pages export --package-name com.example.app --product-page winter-sale
appitool firebase releases list -p ios -l 10
appitool firebase firestore query --path users -w 'status == active'
```

### Other commands

```bash
appitool inspect -p ios -c Release --json
appitool marketing render --layout layout.json --content promo.json --font Roboto.ttf -o promo.jpg
appitool marketing batch -f marketing.json -o ./store
appitool clean --derived-data --dry-run
appitool notes --from v0.8.0 --to v0.9.0 -o CHANGELOG_DRAFT.md
appitool slack -m "Build completed successfully."
appitool kokono -m "Confidential deployment completed." --e2e "your_public_key"
appitool kokono -m "UI test failed." --image ./screenshot.png
appitool kokono -m "Production is down." --critical
appitool kokono -m "Build 128 passed." --tag b128
appitool skills install
```

---

## Development

The test suite (Swift Testing) never calls the store APIs: App Store Connect, Google Play, and Firebase calls are answered by in-process HTTP stubs (`Tests/appitoolTests/Support/HTTPStubs.swift`), and file work happens in temporary directories. `MarketingRendererTests` download their fonts (Roboto, Noto Naskh Arabic, Noto Color Emoji, about 16 MB) once per run from pinned GitHub commits, so they need network access.

```bash
swift test --enable-code-coverage
node scripts/coverage.mjs "$(swift test --show-codecov-path)" --markdown
```

### Linux (Docker)

`Docker/Dockerfile` builds the image CI uses (`swift:6.4.3-noble`) plus the Static Linux SDK, the Swift SDK for WebAssembly and binaryen. Build products stay in the `appitool-linux-build` Docker volume, never in the macOS `.build`.

```bash
docker build -t appitool-linux Docker
docker run --rm -v "$PWD":/src -v appitool-linux-build:/build appitool-linux test
docker run --rm -v "$PWD":/src -v appitool-linux-build:/build appitool-linux build
docker run --rm -v "$PWD":/src -v appitool-linux-build:/build appitool-linux wasm
```

`test` runs `swift test` (pass options after it, e.g. `test --filter MarketingRendererTests`); `build` makes the static musl release binary exactly like CI (same `scripts/patch-musl.sh`) and copies it to `.build/linux/appitool-<arch>`; `wasm` builds the marketing renderer's WebAssembly package like the release (`scripts/build-marketing-wasm.sh`) into `.build/marketing-wasm`. The image and the build volume take several GB of disk; `docker volume rm appitool-linux-build` frees the build products.

With [mise](https://mise.jdx.dev), the same commands run with Apple's [`container`](https://github.com/apple/container) as tasks (the image is named `appitool-linux-test`; the container gets 8 GB of memory, since the 1 GB default makes the Swift build thrash):

```bash
mise run linux-image                                   # build the image (again after Docker/Dockerfile changes)
mise run linux-test                                    # swift test; options pass through: mise run linux-test --filter MarketingRendererTests
mise run linux-build                                   # static musl binary into .build/linux/appitool-<arch>
mise run linux-wasm                                    # marketing renderer WebAssembly package into .build/marketing-wasm
mise run linux-shell                                   # bash in the container
```

Coverage per module is on [Codecov](https://codecov.io/gh/appibara-ltd/appitool) (components in `codecov.yml`). Code that drives real system tools or user state is intentionally not unit-tested: the macOS keychain, `xcodebuild` / Gradle builds, Match Git clones under `~/.appitool`, provisioning profile installation, and `self-update` binary replacement.

### CI

- **Tests** (`.github/workflows/tests.yml`) run on every pull request and on demand (**Run workflow**, or `gh workflow run tests.yml --ref main`). They upload coverage to Codecov and check that the static Linux (x86_64) binary still builds.
- **Releases** (`.github/workflows/release.yml`) start from a `v*` tag, or from **Run workflow** with an existing tag. The tag must match `version:` in `Sources/appitool/appitool.swift`. The release reruns the tests on the tagged commit (without Codecov), builds macOS arm64 and Linux x86_64 / arm64, attests the archives, and publishes the GitHub release.
- **Dependencies** (`.github/workflows/dependencies.yml`) run weekly, update Swift packages, and open a pull request when the tests pass.

---

## License

This project is licensed under the MIT License. See the [LICENSE](LICENSE) file for details.
