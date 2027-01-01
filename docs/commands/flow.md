# `appitool flow`

Executes the automated 7-stage release orchestration pipeline (`setup` → `prebuild` → `build` → `postbuild` → `prerelease` → `release` → `postrelease`) with centralized error handling and webhook alerts.

## Synopsis

```bash
appitool flow ios [options]
appitool flow android [options]
```

See [Flow Architecture](/guide/flow-architecture) for full stage-by-stage details and preset behaviors.

---

## `appitool flow ios`

Executes the automated release flow for iOS.

- When `-d appstore` (default) is used, runs **`IOSInternalPreset`** (App Store Connect / TestFlight upload).
- When `-d adhoc` is used, runs **`IOSAdHocPreset`** (ad-hoc signed IPA, Firebase App Distribution upload to `internal` tester group).
- When `-d development` is used, runs **`IOSDevelopmentPreset`** (development-signed IPA via Match `development` profiles and the `development` export method, Firebase App Distribution upload to `internal` tester group). Installs only on devices included in the development provisioning profile.

### Options

| Option / Flag | Default / `.env` Fallback | Description |
|:---|:---|:---|
| `-d, --distribution <method>` | `appstore` | Distribution method: `adhoc`, `development`, or `appstore`. |
| `--dry-run` | `false` | Simulate pipeline execution without modifying Xcode projects, running builds, or uploading binaries. Forces Match `readonly` and skips notifications. |
| `-b, --bundle-id <id>` | `APPLE_BUNDLE_ID` | Target iOS bundle identifier. Auto-detected from Xcode project if omitted. |
| `-s, --scheme <scheme>` | `XCODE_SCHEME` | Xcode scheme to build. Auto-inferred if omitted. |
| `-c, --configuration <config>` | `XCODE_CONFIGURATION` | Build configuration (`Debug`, `Release`). |
| `--prebuilds` | `false` | Use the [Swift packages](/commands/prebuilds#swift-packages) and React Native libraries that [`prebuilds build`](/commands/prebuilds#appitool-prebuilds-build) compiled. Missing libraries come from [rnrepo's server](/commands/prebuilds#using-the-libraries) if it has them. Everything else is compiled with the app. Prepare them with the same `-c`. See [Prebuilt libraries](#prebuilt-libraries-prebuilds). |
| `--compilation-cache` | `false` | Keep Xcode's compiled files under `~/.appitool/ios/<BundleId>/compilationCache/` and reuse them in later builds (Xcode 26 or later). See [Compilation cache](/commands/build#compilation-cache). |
| `--firebase-app-id <id>` | `FIREBASE_IOS_APP_ID` | Firebase App ID for iOS (used for Ad-Hoc / Firebase distribution). |
| `--app-version <version>` | project `MARKETING_VERSION` | Marketing version (`CFBundleShortVersionString`) to build, e.g. `1.2.0`: one to three period-separated integers. Passed to `xcodebuild archive` as `MARKETING_VERSION=<version>`, so `Info.plist` must use `$(MARKETING_VERSION)` (the Xcode default). The project file is not changed. |
| `--build-number <number>` | `max(project, store) + 1` | Build number (`CFBundleVersion`) to build, e.g. `42` or `1.0.42`. Skips the automatic increment. When it is not above the latest store build number, the flow logs it and uses latest + 1 instead (integer build numbers only). |
| `--silent` / `--no-silent` | `true` (`--silent`) | Suppress (`--silent`) or stream (`--no-silent`) `xcodebuild` and Match stdout logs. |
| `--wait-processing` / `--no-wait-processing` | `true` (`--wait-processing`) | Wait for App Store Connect to process the build, which the TestFlight notes need. With `--no-wait-processing` the flow goes on right after the upload and prints the command that sets the notes later. See [After the upload](#after-the-upload-d-appstore). |
| `--processing-timeout <minutes>` | `30` | How long to wait for the processing (1-1440). |
| `--version-check` / `--no-version-check` | `true` (`--version-check`) | With `-d appstore`, stop before building when the version was already released (see [Released version check](#released-version-check-d-appstore)). `--no-version-check` skips it. |
| `--attest` | `false` | Sign SLSA build provenance for the `.ipa` with Sigstore and write `<ipa>.sigstore.json` (see [Build provenance](#build-provenance-attest)). GitHub Actions only. |
| `--attest-key <key>` | `APPITOOL_ATTEST_KEY` | With `--attest`, sign with this ECDSA P-256 private key (file path, Base64, or inline PEM as `--attest-key=<pem>`) instead of the GitHub Actions identity; nothing is logged publicly. |

Plus shared option groups:
- [`AppleCredentialsOptions`](/commands/overview#applecredentialsoptions) (`--apple-key-id`, `--apple-issuer-id`, `--apple-key`)
- [`GoogleCredentialsOptions`](/commands/overview#googlecredentialsoptions) (`-g, --google-key`)
- [`MatchOptions`](/commands/overview#matchoptions) (`--match-git-url`, `--match-git-branch`, `--match-git-token`, `--match-password`, `--keychain-name`, `--keychain-password`, `--team-id`, `--readonly`)
- [`NotificationOptions`](/commands/overview#notificationoptions) (`--slack-url`, `--kokono-url`, `--kokono-token`, `--kokono-public-key`, `--kokono-format`, the Slack and KokoNo [notification templates](#notification-templates))
- [`ReleaseNotesOptions`](/commands/overview#releasenotesoptions) (`--release-notes`, `--notes-from`, `--notes-locale`)

### After the upload (`-d appstore`)

Once the build is uploaded, the flow no longer fails because of the wait. When App Store Connect needs longer than `--processing-timeout`, can't be reached, or doesn't take the notes, the flow shows the reason as a warning, continues with the Git tag and the notifications, and exits with `0`. If the release has notes, it also prints the command that sets them later:

```text
🟡 The build is uploaded, but waiting for it didn't finish: App Store Connect is still processing it
🟡 The TestFlight notes are not set. Set them when the build is processed:
   appitool apple builds update -b com.example.app --app-version 1.2.0 --build-number 42 --release-notes "…"
```

A build that App Store Connect rejects is still an error. See [`apple builds update`](/commands/apple#appitool-apple-builds-update).

### Released version check (`-d appstore`)

Before building, the App Store flow reads the app's App Store versions. If the marketing version (the project's, or `--app-version`) was already approved — `ACCEPTED`, `PENDING_DEVELOPER_RELEASE`, `PENDING_APPLE_RELEASE`, `PROCESSING_FOR_DISTRIBUTION`, `READY_FOR_DISTRIBUTION`, `REPLACED_WITH_NEW_VERSION` (or the older `READY_FOR_SALE`-style states) — or is lower than an approved version, the flow stops with an error: App Store Connect accepts no new builds for that version. `-d adhoc` and `-d development` are not checked, and `--no-version-check` skips the check.

### Examples

```bash
# Release to TestFlight / App Store Connect
appitool flow ios -d appstore -b com.example.app

# Distribute Ad-Hoc IPA via Firebase App Distribution with live build logs
appitool flow ios -d adhoc --no-silent

# Validate configuration and dry-run build increment
appitool flow ios -d appstore --dry-run

# Build an explicit version and build number
appitool flow ios -d appstore --app-version 1.2.0 --build-number 42
```

---

## `appitool flow android`

Executes the automated release flow for Android.

- When `-d appstore` (default) is used, runs **`AndroidInternalPreset`** (Google Play Console `internal` track).
- When `-d adhoc` is used, runs **`AndroidAdHocPreset`** (`release` build signed with the Match/release keystore, Firebase App Distribution upload to `internal` tester group).
- When `-d development` is used, runs **`AndroidDevelopmentPreset`** (`debug` build signed by the project's Gradle debug signing config — no Match keystore — Firebase App Distribution upload to `internal` tester group).

### Options

| Option / Flag | Default / `.env` Fallback | Description |
|:---|:---|:---|
| `-d, --distribution <method>` | `appstore` | Distribution method: `adhoc`, `development`, or `appstore`. |
| `--dry-run` | `false` | Validate configuration, resolve Match keystore, inspect remote `versionCode`, and simulate upload without building or mutating state. |
| `--package-name <name>` | `GOOGLE_PACKAGE_NAME` | Target Android package name. Auto-detected from Gradle if omitted. |
| `--format <format>` | `aab` for `appstore`; `apk` for `adhoc`/`development` | Packaging format (`aab` or `apk`). `-d appstore` requires `aab` (Google Play rejects APKs); `--format apk` with `appstore` fails validation. |
| `--flavor <name>` | `ANDROID_FLAVOR` | Gradle product flavor (e.g., `production`, `staging`). Builds `:app:bundle<Flavor>Release` / `:app:assemble<Flavor>Release`, resolves flavor-specific `applicationId` (when `--package-name` is omitted), `versionName`, and `versionCode`, and names the artifact `<Target>_<flavor>_release`. |
| `--firebase-app-id <id>` | `FIREBASE_ANDROID_APP_ID` | Firebase App ID for Android (used for Ad-Hoc / Firebase distribution). |
| `--app-version <name>` | project `versionName` | `versionName` to build, e.g. `1.2.0`. Set on every variant output, replacing flavor or build type `versionNameSuffix`. Without it the project's `versionName` is kept as is. |
| `--build-number <code>` | `max(project, store) + 1` | `versionCode` to build: an integer from `1` to `2100000000`. Skips the automatic increment. When it is not above the latest store `versionCode`, the flow logs it and uses latest + 1 instead. |
| `--silent` / `--no-silent` | `true` (`--silent`) | Suppress (`--silent`) or show (`--no-silent`) Gradle and Match output. |
| `--prebuilds` | `false` | Use the React Native libraries that [`prebuilds build`](/commands/prebuilds#appitool-prebuilds-build) compiled. Missing ones come from [rnrepo's server](/commands/prebuilds#using-the-libraries) if it has them, and are compiled with the app if not. Prepare them with the same `--flavor`, and with `-c Debug` for `-d development`. See [Prebuilt libraries](#prebuilt-libraries-prebuilds). |
| `--max-workers <n>` | `ANDROID_MAX_WORKERS`, else Gradle's default (CPU cores) | Maximum parallel Gradle workers, passed as Gradle `--max-workers`. Lower it (e.g. `2`) when a small CI runner runs out of memory; overrides `org.gradle.workers.max`. Must be at least `1`. |
| `--version-check` / `--no-version-check` | `true` (`--version-check`) | With `-d appstore`, stop before building when the `versionName` was already released on production (see [Released versionName check](#released-versionname-check-d-appstore)). `--no-version-check` skips it. |
| `--attest` | `false` | Sign SLSA build provenance for the `.aab`/`.apk` with Sigstore and write `<artifact>.sigstore.json` (see [Build provenance](#build-provenance-attest)). GitHub Actions only. |
| `--attest-key <key>` | `APPITOOL_ATTEST_KEY` | With `--attest`, sign with this ECDSA P-256 private key (file path, Base64, or inline PEM as `--attest-key=<pem>`) instead of the GitHub Actions identity; nothing is logged publicly. |

Plus shared option groups:
- [`GoogleCredentialsOptions`](/commands/overview#googlecredentialsoptions) (`-g, --google-key`)
- [`MatchStorageOptions`](/commands/overview#matchstorageoptions) (`--match-git-url`, `--match-git-branch`, `--match-git-token`, `--match-password`)
- [`NotificationOptions`](/commands/overview#notificationoptions) (`--slack-url`, `--kokono-url`, `--kokono-token`, `--kokono-public-key`, `--kokono-format`, the Slack and KokoNo [notification templates](#notification-templates))
- [`ReleaseNotesOptions`](/commands/overview#releasenotesoptions) (`--release-notes`, `--notes-from`, `--notes-locale`)

### Released versionName check (`-d appstore`)

Before building, the Google Play flow reads the app's tracks. If a **production** release with status `completed`, `inProgress`, or `halted` is named after the `versionName` (the project's, or `--app-version`) — as `1.2.0`, or Play Console's default `60 (1.2.0)` — the flow stops with an error. Play itself accepts a reused `versionName`; this check prevents shipping a new build under one already live. Internal and other testing tracks are not checked, and when the tracks cannot be read the flow logs a warning and continues. `-d adhoc` and `-d development` are not checked, and `--no-version-check` skips the check.

### Examples

```bash
# Build AAB and upload to Google Play Console internal track
appitool flow android -d appstore --package-name com.example.app

# Build APK and distribute to Firebase App Distribution
appitool flow android -d adhoc --no-silent

# Build the production flavor AAB and upload to Google Play Console internal track
appitool flow android -d appstore --flavor production

# Dry-run Android Ad-Hoc flow
appitool flow android -d adhoc --dry-run

# Limit Gradle to 2 parallel workers on a small CI runner
appitool flow android -d appstore --max-workers 2

# Build an explicit versionName and versionCode
appitool flow android -d appstore --app-version 1.2.0 --build-number 60
```

---

## Notification templates

::: v-pre
Flow sends one notification when a release succeeds and one when it fails, to Slack and KokoNo (whichever is configured). Optional templates customize each provider's title and message; each can be set with an option or its `.env` / environment variable:

| Option | Environment | Used for |
|:---|:---|:---|
| `--slack-success-title <text>` | `SLACK_SUCCESS_TITLE` | Appended to the Slack success title `🟢 AppiFlow <platform icon> <distribution icon>`. |
| `--slack-success-message <text>` | `SLACK_SUCCESS_MESSAGE` | Replaces the Slack success message `Release completed successfully.` |
| `--slack-failure-title <text>` | `SLACK_FAILURE_TITLE` | Appended to the Slack failure title `💥 AppiFlow <platform icon> <distribution icon>`. |
| `--slack-failure-message <text>` | `SLACK_FAILURE_MESSAGE` | Replaces the Slack failure message (the error text). |
| `--kokono-success-title <text>` | `KOKONO_SUCCESS_TITLE` | Appended to the KokoNo success title (same default as Slack). |
| `--kokono-success-message <text>` | `KOKONO_SUCCESS_MESSAGE` | Replaces the KokoNo success message. |
| `--kokono-failure-title <text>` | `KOKONO_FAILURE_TITLE` | Appended to the KokoNo failure title. |
| `--kokono-failure-message <text>` | `KOKONO_FAILURE_MESSAGE` | Replaces the KokoNo failure message (the error text). |

- An unset or empty template keeps the default text. Slack always gets the status color and metadata fields (`Platform`, `Version`, …); KokoNo always gets the metadata lines after the message, within its 2,048-character limit (titles are cut to 100).
- `{{name}}` (spaces inside the braces allowed) is replaced with a variable below. A variable without a value in this run (for example `{{flavor}}` on iOS) becomes empty. An unknown name stays as written and a warning lists it.
- Slack templates are sent as Slack mrkdwn: `*bold*`, `<!here>`, `<@U012ABC>`, `<https://example.com|links>` work, and variable values are escaped so an error message containing `<` or `&` is shown as written. KokoNo templates are plain text and values are inserted as they are.
- In `.env`, `\n` inside double quotes is a line break.
- With `--dry-run` nothing is sent, but each provider's rendered title and message are printed.
- Credentials, passwords, tokens, webhook URLs and the signed Firebase download link are never available as variables.
- The [`slack`](/commands/slack#templates) and [`kokono`](/commands/kokono#templates) commands use the same syntax and the same environment variables when `-m` is omitted.

```bash
SLACK_SUCCESS_TITLE="{{version}} ({{build_number}})"
SLACK_SUCCESS_MESSAGE="<!here> {{bundle_id}} is out on {{distribution}} in {{duration}}.\nTag: {{git_tag}}"
SLACK_FAILURE_MESSAGE="<!here> {{failing_stage}} failed after {{duration}}:\n{{error}}"
KOKONO_SUCCESS_MESSAGE="{{version}} ({{build_number}}) is on {{distribution}}"
KOKONO_FAILURE_MESSAGE="{{failing_stage}}: {{error}}"
```

### Flow variables

Always defined; empty when unknown in this run.

| Variable | Value |
|:---|:---|
| `{{status}}` | `success` or `failure` |
| `{{platform}}` | `ios` or `android` |
| `{{platform_icon}}` | 🍎 or 🤖 |
| `{{distribution}}` | `appstore`, `adhoc` or `development` |
| `{{distribution_icon}}` | 🚀, 🧪 or 🛠️ |
| `{{version}}` | Version (marketing version / versionName) |
| `{{build_number}}` | Build number (CFBundleVersion / versionCode) |
| `{{bundle_id}}` | iOS bundle ID or Android package name |
| `{{scheme}}` | Xcode scheme (iOS) |
| `{{configuration}}` | Xcode build configuration (iOS) |
| `{{target}}` | Xcode app target (iOS) |
| `{{team_id}}` | Apple team ID (iOS) |
| `{{flavor}}` | Gradle product flavor (Android) |
| `{{format}}` | `aab` or `apk` (Android) |
| `{{firebase_app_id}}` | Firebase app ID |
| `{{preset}}` | Flow preset name |
| `{{release_tag}}` | Release Git tag name (`🍏_<version>_<build>[_adhoc]`) |
| `{{release_notes}}` | Release notes (`--release-notes` or generated from Git) |
| `{{artifact_paths}}` | Built artifact paths, comma-separated |
| `{{project_dir}}` | Project directory path |
| `{{duration}}` | Elapsed time, e.g. `4m 12s` |
| `{{failing_stage}}` | Stage that failed, e.g. `🔨 Build Compilation` (failure only) |
| `{{error}}` | Error message (failure only) |

### Stage variables

Recorded by the stages as the flow runs; empty when the stage that sets them did not run (for example App Store variables on Android).

| Variable | Value |
|:---|:---|
| `{{git_tag}}` | Release Git tag that was created and pushed |
| `{{export_method}}` | Xcode export method (`app-store-connect`, `release-testing`, ...) |
| `{{ipa_path}}` | Exported IPA path |
| `{{appstore_version}}` | Latest App Store Connect version before the upload |
| `{{appstore_build_number}}` | Latest App Store Connect build number before the upload |
| `{{appstore_uploaded_version}}` | Version uploaded to App Store Connect |
| `{{appstore_uploaded_build_number}}` | Build number uploaded to App Store Connect |
| `{{appstore_build_upload_id}}` | App Store Connect build upload ID |
| `{{appstore_build_id}}` | App Store Connect build ID |
| `{{android_package_name}}` | Package name from the Android manifest |
| `{{android_application_id}}` | applicationId from build.gradle |
| `{{android_namespace}}` | namespace from build.gradle |
| `{{android_version_name}}` | versionName from build.gradle |
| `{{android_version_code}}` | versionCode from build.gradle |
| `{{android_flavors}}` | Product flavors, comma-separated |
| `{{gradle_task}}` | Gradle task that built the artifact |
| `{{gradle_build_type}}` | Gradle build type (`release`, `debug`) |
| `{{googleplay_version}}` | Latest Google Play version before the upload |
| `{{googleplay_version_code}}` | Google Play version code (latest, then uploaded) |
| `{{googleplay_edit_id}}` | Google Play edit ID |
| `{{googleplay_track}}` | Google Play track (`internal`) |
| `{{firebase_version}}` | Latest Firebase App Distribution version before the upload |
| `{{firebase_build_number}}` | Latest Firebase App Distribution build number before the upload |
| `{{firebase_release_name}}` | Firebase App Distribution release resource name |
| `{{firebase_console_uri}}` | Firebase console link of the release |
| `{{firebase_testing_uri}}` | Tester link of the release |
| `{{firebase_test_groups}}` | Firebase tester groups |
| `{{attestation_path}}` | Signed build provenance bundle path (`--attest`) |
:::

## Prebuilt libraries (`--prebuilds`)

For React Native apps, and for all iOS apps with [Swift packages](/commands/prebuilds#swift-packages). The `build` stage uses what [`prebuilds build`](/commands/prebuilds) compiled. Missing packages are compiled with the app. Missing React Native libraries come from rnrepo's server if it has them, and are compiled with the app if not. [Check which libraries come from there](/commands/prebuilds#using-the-libraries), and use the `denyList` for those that must not.

```bash
appitool prebuilds build
appitool flow ios --prebuilds
appitool flow android --prebuilds
```

- **Same build as the flow:** prepare the libraries for what the flow builds.

  | Flow | Matching libraries |
  |:---|:---|
  | `flow ios` | `prebuilds build -p ios` |
  | `flow ios -c Release-Staging` | `prebuilds build -p ios -c Release-Staging` |
  | `flow android`, also with `-d adhoc` | `prebuilds build -p android` |
  | `flow android --flavor staging` | `prebuilds build -p android --flavor staging` |
  | `flow android -d development` | `prebuilds build -p android -c Debug` |

  Without `-c` and `XCODE_CONFIGURATION`, `flow ios` takes the configuration from the Xcode project. The log names the matching `prebuilds build` command when libraries are missing.
- **iOS:** a React Native app is built in a [temporary clone](/commands/prebuilds#ios-app-builds), made after the flow has set signing and the build number.
- **Dry run:** `--dry-run` shows how many libraries would be reused.
- **With `--attest`:** the provenance lists each prebuilt file with its SHA-256, and those from rnrepo's server also with their address.
- **In CI:** see the [GitHub Actions example](/commands/prebuilds#github-actions).

---

## Build provenance (`--attest`)

With `--attest`, the `postbuild` stage signs an [SLSA provenance](https://slsa.dev/spec/v1.0/provenance) statement for the verified artifact with [Sigstore](https://www.sigstore.dev) (via [sigstore-swift](https://github.com/appibara-ltd/sigstore-swift)) and writes the bundle next to it as `<artifact>.sigstore.json`. The statement follows the [appitool iOS build type](/buildtypes/ios/v1) or [Android build type](/buildtypes/android/v1): the artifact's sha256 (plus the `.dSYM.zip` on iOS), the flow's parameters, the source repository and commit, the appitool version, the prebuilt libraries (`--prebuilds`), and the workflow run.

- **Where it runs:** GitHub Actions only; the statement records the workflow run. Keyless signing needs `permissions: id-token: write`: appitool requests the job's OIDC token (audience `sigstore`) and fails before the flow starts if it cannot.
- **How it signs (keyless, the default):** an ephemeral key, a short-lived certificate from public-good Fulcio for the workflow's identity, an entry in public-good Rekor, and an RFC 3161 timestamp, using the services in Sigstore's public signing config. The bundle is verified against Sigstore's trusted root before it is written.
- **Privacy:** the Rekor log is public and permanent. It records the certificate, which names the repository, workflow, ref and commit, and the artifact digests. This happens for private repositories too: for those, sign with a private key instead.
- **Dry run:** `--dry-run` only logs what would be signed.

### Signing with a private key (`--attest-key`)

With `--attest-key` (or `APPITOOL_ATTEST_KEY`), `--attest` signs with your ECDSA P-256 private key instead: no Fulcio certificate and no Rekor entry, so nothing about the build is published. The signature gets an RFC 3161 timestamp from Sigstore's public timestamp authority, which only sees a hash of the signature, so verifiers can tell when it was signed. The OIDC token (`id-token: write`) is not needed.

The trade-off: the attestation proves that the holder of the key signed it, not that a particular repository's workflow did, and anyone who can read the key or change the workflow can sign. Keep the key in a GitHub Actions secret and share only the public key with verifiers.

```bash
# Create attest-key.pem (private; keep it secret) and attest-key.pub.pem
appitool attestation keys create
```

See [`attestation keys create`](/commands/attestation). Keys made with OpenSSL work too (`openssl ecparam -name prime256v1 -genkey -noout | openssl pkcs8 -topk8 -nocrypt -out attest-key.pem`).

```yaml
steps:
  - run: appitool flow ios -d adhoc --attest
    env:
      APPITOOL_ATTEST_KEY: ${{ secrets.APPITOOL_ATTEST_KEY }}
```

Verify with the public key:

```bash
appitool attestation verify -f MyApp.ipa --bundle MyApp.ipa.sigstore.json --key attest-key.pub.pem -b com.acme.myapp -d adhoc
```

```yaml
permissions:
  contents: write   # appitool pushes the release tag
  id-token: write   # --attest: OIDC token for Sigstore
steps:
  - run: appitool flow ios -d adhoc --attest
```

Check the result with [`appitool attestation verify`](/commands/attestation#appitool-attestation-verify):

```bash
appitool attestation verify -f MyApp.ipa --bundle MyApp.ipa.sigstore.json --repo acme/myapp \
  --signer-workflow acme/myapp/.github/workflows/release.yml -b com.acme.myapp -d adhoc
```

