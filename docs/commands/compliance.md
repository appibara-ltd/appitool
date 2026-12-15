# `appitool compliance`

Checks an iOS project, a built app, a run of the app on the iOS Simulator, or any mix of them, against the App Store Review Guidelines before you submit it, and reports a GREEN, YELLOW or RED verdict. The scan runs the same on macOS and Linux and only reads files: nothing in the project is built, and the app is only run with `--simulator-app` (macOS with Xcode). `compliance review` prepares the checks a scan can't judge for an agent or a model; it sends nothing unless you pass `--send`.

## Synopsis

```bash
appitool compliance check [options]
appitool compliance review [options]
```

---

## `appitool compliance check`

Scans a project, a built app, or both, read-only. Nothing is built or uploaded, and nothing is run unless `--simulator-app` is given. The only network calls are the clone when `--source` is a git URL, with `--path` the revocation lookups for the app's signing certificates (turn them off with `--no-revocation`), and the requests that `--check-urls` and `--app-store-connect` make, and with `--simulator-app` whatever the app itself requests while it runs.

### What it scans

- **`--source <dir>`** scans that directory.
- **`--source <git URL>`** clones the repository (full history) into a temporary directory, scans it and deletes the clone. A URL that starts with `-` is refused, and the URL is passed to `git clone` after `--`, so it is never read as an option.
- **No `--source`** scans the enclosing git repository, or the current directory when it is not inside one.
- **`--path <app>`** also inspects a built `.ipa`, `.app` or `.xcarchive` (see [Built-app checks](#built-app-checks)). With `--path` and no `--source`, only the built app is inspected. Pass a signed ad hoc or App Store build here: a simulator app works too, but it is only signed to run locally, so its signing and entitlement checks can't stand in for the build you submit.
- **`--simulator-app <app>`** runs a simulator `.app` on iOS Simulators the run creates and deletes (see [Runtime checks](#runtime-checks)). It can be combined with `--path` for one report.

The layout is detected automatically: the app target's source directory and `Info.plist` from the `.xcodeproj` (falling back to the directory with an app entry point and the most Swift files), the store assets folder (see [Store listing and screenshots](#store-listing-and-screenshots)), the String Catalog, `PrivacyInfo.xcprivacy`, paywall views and the store locales. Dependency and build directories (`Pods`, `Carthage`, `.build`, `build`, `DerivedData`, `SourcePackages`, `checkouts`, `.swiftpm`, `.claude`, `worktrees`, `node_modules`, `vendor`, `.git`) are never scanned. React Native (with Expo, and an app inside an npm workspace), Flutter (also in `app/`) and Kotlin Multiplatform projects are recognized from their files; with `--code-rules`, React Native, Expo and Flutter apps also get the [code checks](#react-native-expo-and-flutter-code-checks), and every recognised app, native too, gets the code checker's own checks.

When the `Info.plist` sits in a folder without sources (`MyApp/Supporting Files/Info.plist`), the source directory is the nearest folder above it that has Swift or Objective-C files. The Info.plist checks read the file as a property list (XML or binary, any formatting) together with the app target's `INFOPLIST_KEY_*` build settings, which Xcode writes into the built `Info.plist`. A project that generates its `Info.plist` (`GENERATE_INFOPLIST_FILE`) and keeps purpose strings, the tracking text or `ITSAppUsesNonExemptEncryption` in build settings is checked like one with a file; a key in the file wins over a build setting.

### Store listing and screenshots

The store-listing and screenshot checks read the same folder [`apple metadata`](./apple.md#metadata-appitool-apple-metadata) and [`apple assets`](./apple.md#assets-appitool-apple-assets) download to and upload from:

```text
<store assets>/
  metadata/review_notes.txt, review_demo_account_name.txt, …   app-level fields
  en-US/metadata/name.txt, subtitle.txt, description.txt, keywords.txt,
                 promotional_text.txt, whats_new.txt, support_url.txt,
                 privacy_policy_url.txt, marketing_url.txt, …
  en-US/iphone-67/01.png, …                                    screenshots, one folder per display type
  en-US/header/, en-US/search/                                 creative assets (not checked)
```

The folder is the first of:

1. `--store-assets <dir>`
2. `storeAssetsDir` in `.compliance.json`
3. `$STORE_ASSETS_PATH/apple/`
4. An `apple/` folder in the project that holds `metadata/`, or a locale folder with `metadata/` or screenshot folders (the shallowest one when there are several)
5. `~/.appitool/assets/<bundle id>/apple/`, when it exists. The bundle id comes from `-b`/`--bundle-id`, `APPLE_BUNDLE_ID` in `.env`, or the main target of the scanned project's Xcode project (in its root or `ios/` folder), else, with no Xcode project, `ios.bundleIdentifier` from its Expo config (see [Configuration](/guide/configuration)). That is `--source` when it is a folder, else the repository; a git URL and `--path` alone are not read for it.

Run `appitool apple metadata download` and `appitool apple assets download` first to check the listing as it is in App Store Connect. Without a store assets folder the store-listing checks are reported as not audited.

### Verdict

| Verdict | When |
|:---|:---|
| 🔴 RED | 1 or more failures that nobody suppressed or waived |
| 🟡 YELLOW | No failure, 5 or more warnings |
| 🟢 GREEN | Otherwise |

Checks that could not run (for example, no store assets folder) are reported as **not audited**. They never change the verdict.

The command exits with code 0 whatever the verdict, unless `--fail-on` (or `APPITOOL_COMPLIANCE_FAIL_ON`) says otherwise. A run that cannot finish, such as a broken config or a source that can't be cloned, always exits non-zero.

### Options

| Option / Flag | Default | Description |
|:---|:---|:---|
| `--source <dir\|url>` | Enclosing git repository, else the current directory | Project to scan: a directory or a git URL. |
| `--path <file>` | — | Built app to inspect: an `.ipa`, `.app` or `.xcarchive`. Read only, never run. Alone, only the built-app checks run; with `--source`, both run into one report. |
| `--simulator-app <app>` | — | Simulator `.app` (from [`build ios --simulator`](/commands/build#simulator-builds)) to run for the [runtime checks](#runtime-checks). Needs macOS with Xcode. |
| `--repeats <n>` | `3` | With `--simulator-app`, how many times to launch the app, each on a freshly erased simulator. A verdict needs three or more. |
| `--ipad` | Off | With `--simulator-app`, also judge the layout on an iPad simulator. |
| `--demo-login` | Off | With `--simulator-app`, sign in with a test or sandbox demo account (see [Demo sign-in](#demo-sign-in)). |
| `--runtime-transcript <file>` | — | With `--simulator-app`, the results of the checks driven by hand on the simulator (see [Hand-driven checks](#hand-driven-checks)). |
| `--review-answers <file>` | — | Answers of the [semantic review](#appitool-compliance-review), reported in their own advisory section. They never change the verdict. |
| `--revocation` / `--no-revocation` | `--revocation` | With `--path`, check whether the signing certificates were revoked (see [Built-app checks](#built-app-checks)). |
| `--apple-key-id`, `--apple-issuer-id`, `--apple-key` | `APPLE_KEY_ID`, `APPLE_ISSUER_ID`, `APPLE_KEY` in `.env` | App Store Connect API key. Required with `--app-store-connect`; otherwise optional and used only as the revocation fallback. |
| `-o, --output <file>` | — | Write the report to this file. The extension picks the format: `.md`, `.json` or `.sarif` (anything else writes Markdown). |
| `--format <md\|json\|sarif>` | From the `-o` extension | Report format. Without `-o`, the report is printed to stdout and notices go to stderr. |
| `--config <file>` | `.compliance.json` in the scanned project | Config file (see below). |
| `--rules <file>` | `.compliance-rules.json` in the scanned project | Custom rules file (see [Custom rules](#custom-rules-compliance-rules-json)). |
| `--store-assets <dir>` | See [Store listing and screenshots](#store-listing-and-screenshots) | Store assets folder with `<locale>/metadata/*.txt` and `<locale>/<display type>/` screenshots. |
| `--metadata` | Off | Also review the store listing in the store assets folder (see [Store listing review](#store-listing-review)). |
| `--check-urls` | Off | With `--metadata` (implied), send a HEAD request to each privacy policy and support URL. |
| `--app-store-connect` | Off | With `--metadata` (implied), read the store listing from App Store Connect instead of the store assets folder (see [Store listing review](#store-listing-review)). Needs the App Store Connect API key. |
| `--app-id <id>` | — | With `--app-store-connect`, the App Store Connect App ID (numeric; takes precedence over `--bundle-id`). |
| `--app-version <version>` | Editable version, else the newest | The version being submitted. With `--app-store-connect`, the App Store version to read; with `--code-rules`, the version the project's own is compared with (`config-version-mismatch`). |
| `-b, --bundle-id <id>` | `APPLE_BUNDLE_ID` in `.env`, else the scanned project's Xcode project (root or `ios/`), else its Expo config | Bundle identifier that locates `~/.appitool/assets/<bundle id>/apple/` and, with `--app-store-connect`, the app (when `--app-id` is not set, it is looked up by this bundle id). |
| `--exclude <glob>` | — | Path glob to leave out of the scan, on top of the paths in `.compliance-ignore`. Repeatable, or comma-separated. |
| `--include <dir>` | — | Extra directory to scan alongside the project. Repeatable. The layout is still detected from `--source`. |
| `--rulebook <dir\|url>` | `APPITOOL_COMPLIANCE_RULEBOOK`, else `rulebook` in the config | Rulebook folder: one rule per `.yaml`, `.yml` or `.json` file, plus `version.json`. A git URL is cloned first (see [Rulebook](#rulebook)). Adds each matching rule's severity, risk, fix and rejection history to the findings. See [Rulebook](#rulebook). |
| `--rulebook-only` | — | Keep only the findings of checks a rulebook rule names; the rest are left out of the verdict and the reports, and listed once by rule id. Checks that could not run stay. Needs a rulebook; without one, a notice says the flag had no effect. |
| `--code-rules <dir\|url>` | `APPITOOL_COMPLIANCE_CODE_RULES`, else `codeRules` in the config | Code rules folder (`signals.yaml` and `capabilities.yaml`, optionally `privacy-manifest.yaml`, `commonly-used-sdks.yaml` and `apple-fonts.yaml`), or a git URL to clone it from, the same way as `--rulebook` (see [Rulebook](#rulebook)), for the React Native, Expo and Flutter code checks, the code checker's own checks and its build configuration checks. See [React Native, Expo and Flutter code checks](#react-native-expo-and-flutter-code-checks). |
| `--gitleaks-report <file>` | gitleaks run by appitool, when installed | A gitleaks JSON report of the repository's whole git history. Each leaked credential is reported by file, commit and gitleaks rule, never by value. See [Credentials in the git history](#credentials-in-the-git-history). |
| `--gitleaks` / `--no-gitleaks` | `--gitleaks` | Without `--gitleaks-report`, run gitleaks over the scanned repository's history when it is on `PATH`. `--no-gitleaks` skips it. |
| `--baseline <file>` | — | Treat the findings in a `--save-baseline` file as accepted: they are counted as suppressed and leave the verdict. |
| `--save-baseline <file>` | — | Save this run's live failures and warnings as a baseline file. |
| `--fail-on <red\|yellow\|never>` | `APPITOOL_COMPLIANCE_FAIL_ON`, else `never` | Exit with code 1 at this verdict: `red` fails on RED, `yellow` fails on YELLOW or RED. The flag wins over the variable, so a CI-wide setting can be turned off for one run with `--fail-on never`. Any other value in the variable stops the run. |
| `--slack` | — | Post a short summary to Slack. See [Slack summary](#slack-summary). |
| `--slack-on <red\|yellow\|always>` | `red` | With `--slack`, the verdicts that post: `red`, `yellow` (YELLOW or RED) or `always`. A run that does not complete always posts. |
| `--silent` / `--no-silent` | `--silent` | `--no-silent` also prints each failure, warning and not-audited check in the console. |

Without `-o` or `--format`, only the console summary is printed.

### Reports

- **Markdown** (`-o report.md`): the verdict, the detected inputs, a summary table, failures, warnings grouped by guideline, checks that were not audited, suppressed issues, findings resolved by built-app or runtime checks, passed checks and the guideline coverage. Each guideline links to Apple's live App Review Guidelines; no guideline text is bundled.
- **JSON** (`-o report.json`): `tool`, `version` (the appitool version), `verdict`, `summary` and `findings`, with a `detail` array on each finding. Each finding has a stable `id` (the first 16 hex digits of SHA-256 over rule, file, line and message), `rule_id`, `severity` (`FAIL`, `WARN`, `PASS`, `SKIP`, or `RESOLVED` for a source finding a built-app or runtime check disproved), `guideline`, `message`, `file`, `line`, `evidence`, `confidence`, `needs_build_verification`, `guideline_url`, `resolved_by`, `runtime_target`, `build_config` and `suppressed`. A `coverage_sections` object counts the guideline sections the run touched and lists the review routes that did not run. When a message shortens a long list (the user ids a Remote Config default lists, for example) to its first three items and a count of the rest, the finding gets a `lists` object with every item, keyed by the setting's name; the Markdown report, the console and the Slack summary show only the short form.
- **SARIF 2.1.0** (`-o report.sarif`): live failures as `error` and warnings as `warning`, for code-scanning tools.

With a rulebook, a failure or warning that answers to one of its rules carries it: the JSON finding gets a `rulebook` object (`id`, `title`, `guideline`, `severity` `block` or `warn`, `risk` `high` or `null`, `fix`, `via_ref` and the `history` of App Review rejections), SARIF adds `rulebookRule`, `rulebookSeverity`, `risk` and `fix` to the result's properties, and the Markdown report prints the rule, its fix and how often it was rejected, with high-risk warnings first under **Warnings, high risk**. The JSON report gets a `knowledge` object and the Markdown report a line under the verdict saying which rulebook was used. A run without a rulebook prints neither, as before.

With `--rulebook-only`, the JSON report gets `"rulebook_only": {"left_out": [rule ids]}` and the Markdown report lists the same ids under the knowledge line. With a waivers file, the JSON report gets a `waivers` object (`file`, `in_force`, `waived_findings` and the `ignored` entries with the reason), each waived finding a `waiver` object (`rule`, `reason`, `approved_by`, `expires`), and `summary.waived` counts them. The Markdown report adds a **Waived** row to the summary and a **Waived** section with each waived finding and every waiver that was not applied. SARIF leaves waived findings out, as it does suppressed ones.

With `--review-answers`, the Markdown report adds a **Semantic review (advisory)** section and the JSON report a `semantic_review` object (`advisory`, `catalog_version`, `reviewer`, `counts` and one entry per check in `results`). Neither counts toward `summary` or the verdict. SARIF leaves the semantic review out.

### Config: `.compliance.json`

Every key is optional; a missing key, or the value `"auto"`, means "detect it".

The path keys (`iosSourceDir`, `storeAssetsDir`, `xcstringsPath`, `reviewPrepNotes`) of the scanned project's own `.compliance.json` must stay inside the project: a value that leads outside it (an absolute or `~/` path, `..`, or a symlink) is ignored, the setting is detected instead, and a notice names it. A cloned repository can't make the scan read files elsewhere on the machine. A config passed with `--config` may point anywhere.

```json
{
  "iosSourceDir": "ios/MyApp",
  "storeAssetsDir": "store-assets/apple",
  "xcstringsPath": "ios/MyApp/Localizable.xcstrings",
  "reviewPrepNotes": "docs/review-notes.md",
  "paywallGlobs": ["*Paywall*.swift"],
  "locales": ["en-US", "de-DE"],
  "disclosureKeys": { "subscription": "subscription_disclosure", "trial": "subscription_trial_disclosure" },
  "optionalChecks": { "familyControls": true },
  "demoLogin": {
    "user": "review@example.com",
    "successText": "Welcome back",
    "failureText": "Incorrect email or password",
    "environment": "sandbox"
  }
}
```

`demoLogin` is only read with `--demo-login`; see [Demo sign-in](#demo-sign-in).

`login` (`required`, `optional` or `none`) says whether the app needs a sign-in, for the demo account check of the [store listing review](#store-listing-review). Any other value is ignored with a notice.

`waivers.maxDays` (default 30) is how far ahead a waiver's `expires` may be; see [Waivers](#waivers).

`sdkRequirements` replaces appitool's schedule of the iOS SDK App Store Connect requires for an upload. Each entry is the lowest SDK major version accepted and the first day it applies (`YYYY-MM-DD`, UTC). The built-in schedule is the iOS 26 SDK from 2026-04-01 and the iOS 27 SDK from 2027-04-01 (Apple names only the month, so each step starts on its first day). Set it when Apple announces a new step, for example `"sdkRequirements": [{ "sdk": 27, "from": "2027-04-01" }, { "sdk": 28, "from": "2028-04-01" }]`. A list that is empty or has an entry without a whole `sdk` or a valid `from` date is ignored with a notice. `xcode-sdk-requirement`, `artifact-sdk` and `dyn-shipped-sdk` read it.

`rulebook` names a rulebook folder, relative to the project, or a git URL to clone it from (see [Rulebook](#rulebook)), used when `--rulebook` and `APPITOOL_COMPLIANCE_RULEBOOK` are not set. Like the path keys, the project's own config can't point a folder outside the project; a URL is always cloned into a temporary folder.

`codeRules` names the code rules folder, or a git URL, the same way, used when `--code-rules` and `APPITOOL_COMPLIANCE_CODE_RULES` are not set.

`historyIgnore` lists the git history leaks that are not secrets, by variable name, path or gitleaks rule; see [Credentials in the git history](#credentials-in-the-git-history).

### Example rulebook and code rules

The repository ships a working rulebook and code rules folder in [`examples/compliance`](https://github.com/appibara-ltd/appitool/tree/main/examples/compliance). [Example rulebook and code rules](/guide/compliance-examples) lists every rule, signal, capability and list in them, and shows how to run against them from a clone or straight from GitHub:

```bash-vue
appitool compliance check \
  --rulebook https://github.com/appibara-ltd/appitool/tree/v{{ $theme.appitoolVersion }}/examples/compliance/rulebook \
  --code-rules https://github.com/appibara-ltd/appitool/tree/v{{ $theme.appitoolVersion }}/examples/compliance/code-rules
```

Copy them into your own repository to change them; the sections below describe each file's format.

### Rulebook

appitool ships no rulebook. Point `--rulebook` at a folder of rules in the format below, and the findings that answer to a rule carry its severity, risk, fix and the App Review rejections behind it. A rule matched by its own id also sets the finding's severity: `block` makes it a FAIL, `warn` a WARN, so the rulebook can move the verdict. A finding a rule names through `ref` (below) keeps appitool's own FAIL or WARN.

`--rulebook`, `APPITOOL_COMPLIANCE_RULEBOOK` and `rulebook` in the config each take a git URL as well as a folder, in that order of precedence: a `--rulebook` folder wins over a URL in the config, and the config's URL is then not cloned. appitool clones the repository into a temporary folder, reads the rulebook from it exactly as from a local folder (same files, same limits) and deletes the clone when the check ends. The report names the rulebook by the URL. The code rules take URLs the same way (`--code-rules`, `APPITOOL_COMPLIANCE_CODE_RULES`, `codeRules`), and their notices name the URL. A GitHub link may point into the repository:

- `https://github.com/org/rules`: the repository's default branch; its root is the rulebook.
- `https://github.com/org/rules/tree/<branch, tag or commit>/<folder>`: that folder at that revision. A branch name with `/` in it works.
- `https://github.com/org/rules/blob/<ref>/<folder>/version.json`: the folder holding that file.

Any other git URL (`git@host:org/rules.git`, `ssh://…`, `https://…/rules.git`) is cloned as given, and its root is the rulebook. git runs without a credential prompt, so a private repository needs SSH access or a URL git can already reach. A URL that can't be cloned stops the check, and the error names the setting it came from.

Each `.yaml`, `.yml` or `.json` file in the folder is one rule; `version.json` (`{"version": 8, "snapshotId": "s-…"}`) says which version the folder is:

```yaml
id: paywall-close-delayed          # lower-case letters, digits and hyphens; the file name without its extension
guideline: "3.1.2"
title: The paywall's close button is hidden or delayed
severity: block                    # block or warn
risk: high                         # optional; high-risk warnings are listed first
history:                           # optional: App Review rejections behind the rule
  - { app: Example, account: team, date: 2026-08-14 }   # date (YYYY-MM-DD) required; app, account and build optional
  - { date: 2026-10-02 }
checks:                            # at least one: precheck, ipa, asc, claude, sim or code
  - { by: code, severity: warn }
fix: Show the close button at once.
```

The `checks` entries name which kind of check answers to the rule: `precheck` the source checks, `ipa` the [built-app checks](#built-app-checks), `asc` the [store listing review](#store-listing-review), `claude` the [semantic review](#appitool-compliance-review), `sim` the [runtime checks](#runtime-checks) and `code` the [code checks](#react-native-expo-and-flutter-code-checks).

A rule answers to a finding in one of two ways, and appitool knows no rule ids of its own:

- **By id:** the rule's `id` is the finding's rule id (`paywall-close-delayed` answers to `paywall-close-delayed` findings). The finding takes the rule's severity, `block` is FAIL and `warn` is WARN, or the severity of the rule's check for the kind of check that found it (a built-app finding uses the rule's `{ by: ipa }` check when it has one, a listing finding its `{ by: asc }` check; for example `banned-content-terms` can warn on the app and block on the listing).
- **By `ref`:** one of the rule's checks names the finding's rule id, as in `{ by: precheck, ref: custom-review-prompt }`. A rule can cover several appitool checks this way, one check entry each (`custom-rating-prompt` can name `custom-review-prompt` and `rating-sentiment-filter`). A finding matched through `ref` keeps appitool's own FAIL or WARN, whatever the rule says, and `ref` wins over the id: a rule can name its own id as a `ref` to keep appitool's severity. `support-privacy-url` reports both the support URL and the privacy policy URL; only its privacy policy finding answers through `ref`.

Some findings stay a WARN whatever the rule says, because they come from pattern heuristics: every code checker finding, and `review-mode`.

`banned-content-terms` and `third-party-ai-brand-in-metadata` also take their word lists (`terms`) from the rule of the same id; without them, those checks are not audited.

`--rulebook-only` runs every check as usual, then keeps only the findings that answer to a rule of the folder (and every check that could not run). The rule ids it left out are listed once: in a notice, in the JSON report and in the Markdown report.

The folder is used rule by rule: the appitool rule ids a rulebook is expected to judge that no rule answers to, by id or `ref`, are named in the knowledge line ("Not in the rulebook: …"), and those findings keep appitool's own text. The whole folder is left unused, with the reason in a notice and in the knowledge line, when it is not a folder, has no rule files, has more than 200 rule files or more than 2 MiB of them, has a file over 20,000 characters, or has a file that does not match the schema above: a missing or empty required field, an unknown `severity` or checker, an `id` that differs from the file name, a `risk` other than `high`, a history date that is not `YYYY-MM-DD`, a rule defined twice, or a `terms` word list that is empty or holds a term with no letter or digit. An unreadable `version.json` only leaves the version unrecorded.

The console prints the same knowledge line before the verdict, for example `Knowledge: version 8 (s-86077aafd415), from ../rules/rulebook.`

### React Native, Expo and Flutter code checks

The source checks read Swift and Objective-C. For a React Native, Expo or Flutter app, `--code-rules <folder or URL>` also reads the app's TypeScript, JavaScript and Dart, its package manifests and its Expo config, and gives the verdicts the source checks give a native app. appitool ships no code rules: point the flag at a folder holding `signals.yaml` and `capabilities.yaml` (see [The code rules folder](#the-code-rules-folder)). A `privacy-manifest.yaml` in the same folder (Apple's Required Reason API categories with the reasons an app and an SDK may give, and the packages that use them) is read when present; without it, the [Expo and React Native privacy manifest](#expo-and-react-native-privacy-manifest) is not checked. Without it, a React Native, Expo or Flutter app gets a `code-checks-not-audited` record next to `framework-not-audited`.

What it reads, all as text (no code is run, no network):

- **The project:** its stack (`expo` or `react-native` in `package.json`, `pubspec.yaml` at the root or in `app/`, else an Xcode project), the iOS app folder and the `Info.plist` the app target's release configuration names in the Xcode project (it may sit below the app folder, in `Environment/Prod/`), with that configuration's `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION`. The walk skips `node_modules`, `Pods`, `build`, `android`, test folders, dot-folders and prebuilt frameworks, never follows links, and stops at 20,000 files, 1 MB per file and 90 seconds. Files left unread make a `code-budget-not-audited` record, and then no code check passes. A JSON file over 1 MB is data (an animation) and is left out without a record.
- **Dependencies:** package names from `package.json` (and its npm workspaces), `pubspec.yaml` (root, `app/`, `modules/*`, `packages/*`; path and SDK dependencies left out), `Podfile.lock`, `Package.resolved` and `Package.swift`. `capabilities.yaml` says which packages mean camera, tracking, ads, purchases, over-the-air updates and so on.
- **Permission texts:** the release `Info.plist` (XML), else `app.json` and `app.config.*`: `NS…UsageDescription` keys and the Expo plugin options `capabilities.yaml` maps to them. A text set by an expression is flagged to check by hand.
- **Signals:** each pattern in `signals.yaml` runs over the source files of its languages with comments stripped (strings kept). Patterns are JavaScript regular expressions. A pattern this engine rejects whole runs alternative by alternative (split at its top-level `|`), in JavaScript's order. An alternative that ends in a lookbehind the engine can't run (one holding a backreference, or longer than it allows) runs in two steps: the part before the lookbehind finds a match, then the lookbehind, with the backreference replaced by the text it captured, is checked against the text before the end of that match. This is how `pw-touchdown-purchase` finds `onPressIn={handler}` whose handler, defined earlier in the same file, starts a purchase. An alternative that still can't run is named in a notice (those shapes are not found), and a signal with no part left is left out with a notice, so the checks that read it see no hits.
- **Remote Config defaults:** `*Default*Config*.json/.ts`, `remote_config_defaults*.dart`, `RemoteConfigDefaults.plist`, and a `REMOTE_CONFIG_DEFAULTS`-style object in a constants or config file. A prod file wins; dev, staging and test files count only when there is no prod one.

What it checks, by rule:

| Rule id | Guideline | On React Native, Expo and Flutter |
|:---|:---|:---|
| `usage-description-crosscheck` | 5.1.1 | A permission used (package or call) without its text, an empty, placeholder or too short text, and a text with no capability behind it |
| `tracking-sdk-no-att` / `att-usage` | 5.1.2 | An ads or attribution SDK without the tracking prompt; the tracking prompt without a real `NSUserTrackingUsageDescription` |
| `subscription-links-restore` | 3.1.2 | A purchase SDK and no paywall with Restore, Terms and Privacy together |
| `custom-review-prompt` | 5.6.1 | The store review prompt called outside a settings or rate screen |
| `ai-provider-consent` | 5.1.2 | A direct AI provider call with no consent screen or flag |
| `executable-code-download` / `ota-updates-enabled` | 2.5.2 | A hot-patch framework or `eval`; an over-the-air update package |
| `account-no-delete` | 5.1.1(v) | Account creation without a delete-account call |
| `siwa-parity` | 4.8 | Google or Facebook sign-in without Sign in with Apple |
| `thirdparty-payment-sdk` | 3.1.1 | A third-party payment SDK |
| `webview-wrapper` / `min-functionality-nav` | 4.2 | Fewer than 3 screen files; a WebView with fewer than 5 |
| `review-mode` | 2.5.19 | Every stack, native too: the app tells the review build apart (a build compared with a Remote Config value, a review flag, a review paywall slot) and branches on it |

The code checker's own checks run on every recognised stack, native Swift and Objective-C too, from the signals and the shipped Remote Config defaults:

| Rule id | Guideline | What it flags |
|:---|:---|:---|
| `redeem-code-outside-iap` | 3.1.1 | A redeem or promo code path of the app's own (a promo call, a redeem module or Remote Config key). Apple's offer-code sheet passes, and with it in the app a redeem row or module only opening it is not a hit |
| `debug-menu-in-prod` | 2.3.1 | A debug panel, logger, hidden gesture or tap counter reachable in release. Behind a compile-time guard (`__DEV__`, `kDebugMode`, `#if DEBUG` up to 5 lines above) or only as a Remote Config key, it needs a look. High risk when the shipped defaults list debug user ids or the code sets the flag to `true` |
| `remote-feature-switch` | 2.3.1 | Needs a look: remote lists or switches that hide content, paywalls or flows, and `…Enabled` / `…Active` / `isActive` defaults shipped `false` (theme, sound, notification, analytics and debug settings left out). Web-to-app sign-in is named for the review notes |
| `paywall-close-delayed` | 3.1.2 | The paywall's close button waits `closeSecs`, has no upper bound, or is hidden, missing or covered. High risk when a shipped `closeSecs` above 0 delays it |
| `purchase-without-deliberate-tap` | 3.1.2 | A purchase on touch-down (`onPressIn`, `onPointerDown`, a first-touch button style, or `onPressIn={handler}` whose handler buys), or on a product-row tap when `packagePaymentTrigger` is on (high risk when a shipped default turns it on) |
| `paywall-trial-emphasis` | 3.1.2(c) | A free-trial toggle or a pre-selected trial on a purchase screen |
| `rating-page-without-action` | 5.6.1 | The store's write-review page opened outside a settings or "Rate us" handler, or behind a remote switch; a store listing opened that way or a star-rating screen that may send only high ratings to the store needs a look |
| `rating-prompt-first-session` | 5.6.3 | The rating prompt requested from an onboarding or "help us grow" step; from a first-session path or behind a session-count check it needs a look |
| `credentials-to-third-parties` | 5.1.2 | An analytics event whose parameters name a password, secret, API key or token (a push or device token is not one) |
| `paywall-price-prominence` | 3.1.2(c) | Needs a look: a countdown or fixed discount in paywall code |
| `purchase-prompt-after-decline` | 5.6 | Needs a look: closing a paywall leads to another paywall or an exit sheet |

A dev, staging or test defaults file never counts as shipped. With no TypeScript, JavaScript, Dart, Swift or Objective-C file read, these rules are not checked.

#### Build configuration checks

The code checker also reads the build configuration: the entitlements, Xcode build settings, `Info.plist`, Expo config, `Podfile`, `eas.json` and the shipped Remote Config defaults. These rules speak only when they find something, so a project with nothing to report gets no line for them. They run on every recognised stack, native too, unless the table says otherwise. Each finding ends with a `Fix:` line saying what to change.

| Rule id | Guideline | What it flags |
|:---|:---|:---|
| `config-push-development` | 2.1 | `aps-environment` set to `development` in the entitlements file the release configuration signs with (else the single tracked one that is not a dev variant's), or in the Expo config's `ios.entitlements` when that config does not also set `production`. Xcode usually rewrites it when exporting for the App Store, so check the signed build |
| `config-version-mismatch` | 2.1 | Only with `--app-version`: the project's version (Xcode, `app.json`/`app.config.*` or `pubspec.yaml`) is lower than the version being submitted, or its build number is 0 (left alone when `eas.json` sets `appVersionSource: remote`). The build pipeline may set both, so confirm what it uploads |
| `config-expo-default-permission-text` | 5.1.1 | Expo only: an Expo package that writes its own generic purpose text (`expo-camera`, `expo-location`, `expo-image-picker` and others) with no text set in its plugin options or under `ios.infoPlist`, and not switched off |
| `config-ats-unused-exception` | 2.1 | An `NSExceptionDomains` entry (in the `Info.plist` or the Expo config) whose domain, or its registrable domain, no source file names. Local hosts are left out; not checked when some source files were not read |
| `config-remote-keys-unread` | 2.3.1 | Shipped Remote Config default keys with a word such as paywall, trial, toggle, rate, review, redeem, close, purchase, offer, gift or discount in their name that no source file reads under any spelling (as written, camelCase, snake_case, kebab-case). A file that names half the keys or more is a key list and does not count as reading them |
| `config-ad-attribution` | 5.1.2 | Google's on-device conversion measurement linked: `RNFirebaseAnalyticsGoogleAppMeasurementOnDeviceConversion` set to true, or the `GoogleAppMeasurementOnDeviceConversion` pod. The App Privacy label must declare ad attribution |
| `config-ipad-native` | 2.4.1 | An app with paywall files: built for iPad (`TARGETED_DEVICE_FAMILY` with 2, `supportsTablet: true`), so App Review may test the paywalls on an iPad; or iPhone-only, so they may run scaled up in compatibility mode. Says which, and asks for a look at that size |
| `config-apple-branding-purchase` | 5.2.5 | Apple's name used as a seal in purchase code ("Secured with Apple", "Protected by Apple", "Verified by Apple", "Apple Secured"), or an Apple security badge image named in it. Apple Pay, Apple Card and the other product names are not flagged |
| `config-background-audio-unused` | 2.5.4 | The build will declare `audio` in `UIBackgroundModes` (the config spells it out, or a plugin adds it: `expo-audio` from SDK 56 unless told not to, `expo-video` when asked), and no source file asks for background playback. Reported as not checked when the plugin's version leaves it unclear or some source files were not read |

On React Native, Expo and Flutter, two source checks also read the cross-platform code:

- `generic-purpose-string` flags a purpose text that, once the words that only ask for access and the app's own name are removed, has fewer than two words left. In the tracking text (`NSUserTrackingUsageDescription`), "ads", "advertising", "personalized" and "deliver" say what tracking is for, so they count as purpose words there ("This identifier will be used to deliver personalized ads to you." passes). The finding ends with "(also: config-generic-purpose-string)", another name for the same check, and replaces the source check's own warning for that rule.
- `permission-priming-cta` flags a button on a screen before the system permission alert labelled like the permission ("Allow Access", "Enable Notifications") in a file or folder that also asks for one. The finding ends with "(also: config-permission-priming)", another name for the same check.

#### Expo and React Native privacy manifest

An Expo or React Native app with no `ios/` folder has no `PrivacyInfo.xcprivacy` to read: the build writes it. With `privacy-manifest.yaml` in the code rules folder, `privacy-manifest-parity` works out what the build ships and compares it with what the app's packages need:

- **Declared:** `ios.privacyManifests` in `app.json` (read as JSON) or `app.config.*` (read as tokens; a part set by an expression or a spread is named, to check by hand).
- **Aggregated:** from React Native 0.73.9 and 0.74.1 (and every later minor), `pod install` merges React Native's own entries and every bundled pod manifest into the app's. The version is the installed one from `package-lock.json`, `yarn.lock`, `pnpm-lock.yaml` or `bun.lock`, else the one `package.json` pins. A range counts only when every version it allows aggregates (`^0.75.0`) or none does (`~0.72.4`); otherwise (`^0.74.0`, `>=0.70`) it is unknown. `privacyManifestAggregationEnabled: false` in `expo-build-properties` turns it off. When React Native's version cannot be read, Expo SDK 51 and later count as aggregating.

It fails when a category a package uses is not shipped (high risk only when it is React Native's own, the aggregation answer is known and nothing is set by an expression), when a declared React Native category lacks a reason React Native uses and nothing aggregates, when a declared category or reason is not one Apple lists for an app, and when a reason only a third-party SDK may give is declared. A packaged library that ships no manifest of its own needs its categories declared by the app even when React Native aggregates. An app whose `ios/` app folder has its own `PrivacyInfo.xcprivacy` keeps the source check that reads it. One prebuilt before `pod install` wrote the manifest is worked out the same way, and that answer replaces the source check's "no manifest" failure.

Every code finding is a WARN marked `— code:`, with its evidence lines (`path:line: quote`, at most 10, each cut at 160 characters) under it; a quote that looks like a password, token or key shows `[credential]` instead. With a rulebook, a code finding is high risk only when the shipped defaults or the code switch the problem on, as described above. For `review-mode` the shipped defaults decide how bad it is: a build or version default below the app's own build or version means review mode is on for the current build, and with a rulebook the finding is high risk; a `999999`-style placeholder keeps it off until the live console lowers it, and an app whose build was not found is said to be unknown.

The code checker's verdict folds into the source checks' by rule: a code warning replaces that rule's PASS and SKIP and sits beside any other warning; a code pass replaces a PASS or SKIP and leaves another check's warning standing, except for `siwa-parity` and `min-functionality-nav` (and `att-usage` when the release plist sits below the app folder), whose source warnings it marks RESOLVED (`resolved_by: code-checker`): the Swift greps can't see a Dart or TypeScript sign-in button or an Expo Router screen. `framework-not-audited` is dropped for an app the code checker covered.

#### The code rules folder

Three YAML files; an unknown key, a malformed entry or an unreadable file leaves the whole folder unused, with the reason in a `code-checks-not-audited` record.

`signals.yaml` (required) lists the code shapes the checks look for. The checks read a signal by its id, so an id they don't know is loaded but not used:

```yaml
signals:
  - id: rm-rc-build-key            # rm- review mode, hc- hidden code, pw- paywall, call-<capability>-<what> a call
    note: The Remote Config key that holds the build under review
    langs: [ts, js, dart, swift, objc, json, plist]
    pattern: '\b(?:appBuildNumber|app_build_number)\b'   # a JavaScript regular expression, single-quoted
    strength: strong               # strong, medium or weak
    # optional: flags (i, m, s, u), multiline: true, paths: { include: [globs], exclude: [globs] }
```

`capabilities.yaml` (required) says which packages and `Info.plist` keys mean which capability (`camera`, `microphone`, `photos`, `location`, `contacts`, `calendar`, `bluetooth`, `health`, `tracking`, `ads`, `attribution`, `analytics`, `purchases`, `paywall-builder`, `remote-config`, `ota`, `webview`, `social-login`, `apple-login`, `store-review`, `push`, `ai`, `payments`, `crypto`, `vpn`), and which Expo plugin option sets which purpose text:

```yaml
capabilities:
  camera:
    npm: [react-native-vision-camera, expo-camera]
    pub: [camera, mobile_scanner]
    pods: [VisionCamera, ExpoCamera]
    plistKeys: [NSCameraUsageDescription]
expoPluginOptions:
  expo-camera:
    cameraPermission: NSCameraUsageDescription
backgroundModes:                   # optional
  remote-notification:
    npm: [react-native-onesignal, "@react-native-firebase/messaging", expo-notifications]
    pub: [firebase_messaging, onesignal_flutter]
    pods: [OneSignalXCFramework, FirebaseMessaging]
    signals: [call-push-request]   # ids from signals.yaml
```

`backgroundModes` (optional) says what shows that a React Native, Expo or Flutter app uses each `UIBackgroundModes` value of its iOS folder's release `Info.plist`: packages and pods that run in that mode, and signals whose hits are the app's own code doing so. The app's own Swift and Objective-C calling the mode's API counts too, and a mode not listed is judged by that alone. A declared mode none of these accounts for is a `background-modes-unused` warning; when every mode is accounted for, the source check's Swift-only warning is resolved. Without the section, the source check's answer stands.

`privacy-manifest.yaml` (optional) lists Apple's Required Reason API categories with the reasons an app and only a third-party SDK may declare, and the packages that use them. `tier: core` marks React Native's and Expo's own packages, whose reasons the app's manifest must give when the build merges nothing in (`library` is any other package); `bundled: true` a package whose own manifest the build merges in when it aggregates:

```yaml
categories:
  NSPrivacyAccessedAPICategoryUserDefaults: { app: [CA92.1, 1C8F.1, AC6B.1], sdkOnly: [C56D.1] }
packages:
  react-native:
    tier: core                     # core or library
    bundled: true
    source: https://github.com/facebook/react-native
    apis:
      NSPrivacyAccessedAPICategoryUserDefaults: [CA92.1]
```

`commonly-used-sdks.yaml` (optional) is Apple's [list of commonly used third-party SDKs](https://developer.apple.com/support/third-party-SDK-requirements/). An app that includes one must ship that SDK's privacy manifest and, for a binary dependency, its signature, or App Store Connect rejects the upload (ITMS-91061). Apple publishes no API for the list, so it lives in this file: when Apple changes it, edit the file. Names are framework, pod or package names, compared without regard to case and with `-` and `_` equal, so add a pod's name when it differs from Apple's (`hermes-engine` for `hermes`). With it, `commonly-used-sdk-privacy` fails a listed SDK without its manifest or signature in the repository, and `artifact-embedded-sdk` does the same in a built app; every other SDK stays "needs a look". The code rules folder is read for a built app alone too when it is named (`--code-rules` or its environment variable), for this list.

```yaml
source: https://developer.apple.com/support/third-party-SDK-requirements/
sdks: [Abseil, AFNetworking, Alamofire, FirebaseCore, hermes, hermes-engine, UnityFramework]
```

`apple-fonts.yaml` (optional) is a snapshot of [Apple's system fonts list](https://developer.apple.com/fonts/system-fonts/): for each font, whether iOS, macOS, tvOS and watchOS install it (`system`), download it on request (`downloadable`) or keep it only so documents open (`document`). `mise run apple-fonts` (or `node scripts/update-apple-fonts.mjs`) regenerates it (see [`appitool fonts`](/commands/fonts#apple-s-system-fonts-list)). With it, `apple-font-bundled` and `artifact-apple-font` add each font's iOS, macOS and tvOS availability to their detail lines, and fonts without Apple's markers that the list names are listed too. It only informs: verdicts are the same with or without it.

### Credentials in the git history

A key that was committed once stays in the git history after it is deleted, and anyone with a clone can read it. appitool searches the history with [gitleaks](https://github.com/gitleaks/gitleaks) (8.19 or later):

- When gitleaks is on `PATH` and the scanned project is a git repository (the enclosing repository, a `--source` folder with `.git`, or a cloned `--source` URL), `compliance check` runs it over the whole history with `--redact=100` and reads its report. Nothing to pass. `--no-gitleaks` turns this off.
- `--gitleaks-report <file>` reads a report you made yourself instead, for example in a CI step that already runs gitleaks:

```bash
gitleaks git --redact=100 --report-format json --report-path gitleaks.json .
appitool compliance check --gitleaks-report gitleaks.json -o report.md
```

If gitleaks is not installed, or the project is not a git repository, the history is left out of the report and no finding is added. If gitleaks is installed but cannot scan (an older version without `gitleaks git`, for example), a notice says so and the history is left out.

From each leak, appitool keeps only the gitleaks rule, the file, the commit (its first 7 characters), the date, and the name of the variable or key the credential was assigned to. The name comes from the start of gitleaks' `Match` (`NAME=…`, `export NAME=…`, `name: …`, `"name": …`), and nothing after the `=` or `:` is read. The `Secret` and every other field are never read, so no credential value reaches the report even if gitleaks was run without `--redact`. Leaks are counted once per rule, file and commit.

appitool leaves nothing out on its own. Some leaks are not secrets: keys that ship inside the app on purpose (Expo's `EXPO_PUBLIC_*` variables, a Firebase client config), or hashes in a lock file. List them under `historyIgnore` in `.compliance.json`:

```json
{
  "historyIgnore": {
    "variables": ["EXPO_PUBLIC_*"],
    "paths": ["*.lock", "package-lock.json", "pnpm-lock.yaml", "google-services.json", "GoogleService-Info.plist"],
    "rules": []
  }
}
```

Each list holds shell-style patterns (`*`, `?`, `[…]`), and a leak that matches any entry is left out:

- `variables` matches the variable or key name. A leak whose match does not start with a name (a bare key or a PEM block) is never matched here.
- `paths` matches the file, both its whole path and its last component, so `*.lock` and `GoogleService-Info.plist` match in any folder.
- `rules` matches the gitleaks rule id, for example `gcp-api-key`.

A value that is not a list of text is ignored with a notice. The report says how many leaks were left out.

The result is one `credentials-in-history` finding:

- **WARN** when leaks remain. The detail lists up to 30 of them as `path @commit (rule)`, and the message counts the rest. The fix is to rotate each credential where it was issued, then remove it from the history (`git filter-repo` or BFG) and force-push. It stays a warning even when a rulebook rule says `block`, and a rulebook rule naming it marks it high risk.
- **PASS** when the report is an empty list, or holds only leaks `historyIgnore` left out.
- **SKIP** when the report cannot be used: it is missing or unreadable, over 20 MB, not JSON, not a list, or a list with no entry that has a file and a commit. A notice gives the same reason.

The JSON report gets a `history` object (`searched`, `reason`, `leaks`, `files`, `ignored`), and the Markdown report a line under the verdict, whenever a report was read.

### Custom rules: `.compliance-rules.json`

Your own checks, run after the built-in ones. Each rule searches one part of the project line by line with a regular expression and is reported under an App Review Guideline, like the built-in checks. Its findings go through the same suppression (`.compliance-ignore`, inline markers, baselines), count toward the verdict and appear in every report format.

```json
{
  "rules": [
    {
      "id": "beta-wording",
      "guideline": "2.2",
      "message": "Beta or test build wording in the app",
      "pattern": "\\b(beta|testflight)\\b",
      "ignoreCase": true,
      "exclude": ["*/Tests/*"]
    },
    {
      "id": "eula-link",
      "guideline": "3.1.2",
      "message": "No Terms of Use (EULA) link in the description",
      "pattern": "apple\\.com/legal/internet-services/itunes/dev/stdeula",
      "in": "store-assets",
      "files": ["description.txt"],
      "when": "absent",
      "severity": "fail"
    }
  ]
}
```

| Key | Default | Description |
|:---|:---|:---|
| `id` | Required | Lowercase letters, digits and single dashes, starting with a letter. Must not be a built-in rule id. Use it in `.compliance-ignore` and in `compliance:ignore <id>` markers. |
| `guideline` | Required | App Review Guideline number, such as `2.1` or `5.1.1(v)`. |
| `message` | Required | What the finding says. |
| `pattern` | Required | Regular expression, matched against one line at a time. |
| `ignoreCase` | `false` | Match regardless of case. |
| `in` | `app` | Where to search: `app` (the iOS source folder and `--include` folders), `repo` (the whole project and `--include` folders) or `store-assets` (the [store assets folder](#store-listing-and-screenshots)). |
| `files` | `*.swift`, `*.m`, `*.mm`, `*.h`; `*.txt` in `store-assets` | File name globs to read. |
| `exclude` | — | Path globs to leave out. |
| `when` | `present` | `present`: each matching line is a finding (at most 50 per rule). `absent`: a finding when no line matches, for text the app must carry. |
| `severity` | `warn` | `warn` or `fail`. |
| `evidence` | `source`; `metadata` in `store-assets` | Evidence class shown on the finding (`source`, `metadata`, `manifest`, `resource`, `build-setting`, `artifact`, `runtime`). |
| `confidence` | `judgment-call` | `validator-blocking`, `review-risk` or `judgment-call`. |

A rule with nothing to search (no iOS source folder, no store assets folder) is reported as not audited. Any problem in the file (invalid JSON, an unknown key, a missing or invalid value, a duplicate id or a built-in id) stops the run and lists every problem, so a broken rule is never skipped without notice. Custom rules run only when a project is scanned, not on a built app alone.

### Checks

Built-in source rules ignore comments (`//` and `/* ... */`) and DEBUG-only code in Swift and Objective-C files (`.swift`, `.m`, `.mm`, `.h`): `#if DEBUG` and `#ifdef DEBUG` branches, and the `#else` / `#elseif` branches of `#if !DEBUG` and `#ifndef DEBUG`. A compound condition such as `#if DEBUG || STAGING` is still scanned, since that code can ship. JavaScript and TypeScript files are scanned as written. Inline `compliance:ignore` markers stay active on the underlying lines. Custom rules in `.compliance-rules.json` match raw lines unless suppressed.

Each finding carries a rule id, which is what `.compliance-ignore` and `compliance:ignore` take.

| Rule id | Guideline | Looks for |
|:---|:---|:---|
| `store-listing-not-audited` | — | No store assets folder, so the store-listing checks did not run (not audited) |
| `framework-not-audited` | — | React Native, Flutter or KMP code that the Swift/ObjC checks under-read (not audited); dropped when the code checks covered the app |
| `code-checks-not-audited` | — | A React Native, Expo or Flutter app without `--code-rules` (or with a folder that was not used), or a stack the code checker did not recognise (not audited) |
| `code-budget-not-audited` | — | The code checker stopped at its file, size or time limit (not audited) |
| `privacy-manifest-parity` | 5.1.1 | Required Reason APIs without a matching entry in the app's own `PrivacyInfo.xcprivacy`, and an app that has none (a manifest inside a `.framework`, `.xcframework` or `.bundle` is that SDK's and never counts as the app's); with `--code-rules`, the manifest an Expo or React Native app with no `ios/` folder ships (see [the code checks](#expo-and-react-native-privacy-manifest)), and for a React Native app with an `ios/` folder but no committed manifest, the code checker's answer replaces the source "no manifest" failure, because `pod install` writes the manifest |
| `vendored-sdk-privacy` | 5.1.1 | Frameworks committed to the repository (a `.framework`, or the device slice of an `.xcframework`): each needs its own `PrivacyInfo.xcprivacy` that gives a reason for every Required Reason API its binary calls, read the same way `artifact-embedded-sdk` and `artifact-reason-api` read a built app; skipped when a binary is a static library or not Mach-O, and silent when no framework is committed. A static SDK's manifest in a committed resource bundle named for it (`Foo.bundle`, `Foo_Privacy.bundle`) counts. An SDK on Apple's commonly used list is left to `commonly-used-sdk-privacy` |
| `commonly-used-sdk-privacy` | 5.1.1 | With `commonly-used-sdks.yaml` in the code rules: each SDK on Apple's list of commonly used SDKs found in the repository must ship its privacy manifest, and an `.xcframework` its signature (`_CodeSignature`), or the upload is rejected (ITMS-91061), so a missing one is a FAIL. Read from committed frameworks and `.xcframework`s, committed resource bundles (a static SDK's manifest), and the pods `Podfile.lock` names: a local pod (`:path`) where it is, any other in the installed `Pods/` folder, including listed binaries a pod repackages. A listed pod that is not installed is reported as not checked |
| `apple-font-bundled` | 2.1 | Font files in the project (`.ttf`, `.otf`, `.ttc`, `.otc`, also inside asset catalogs) that hold a font Apple designs, such as SF Pro or New York. Found by markers inside the file, as App Store Connect finds them: Apple's `OS/2` vendor id (`APPL`), Apple Inc. as copyright holder, trademark owner or manufacturer, or a PostScript name starting with a dot; the file name does not matter. App Store Connect warns (ITMS-91182) and refuses such uploads from 2027-10-01, so it is a WARN before that date and a FAIL from it. With `apple-fonts.yaml` in the code rules, each font's detail line also says whether iOS, macOS and tvOS offer it, for information only; the verdict does not change, and nothing is downloaded or replaced. A font file that can't be read as TrueType or OpenType is a WARN. Fonts under `android/` are left out; silent when the project has no font file. `appitool fonts` shows what is inside a font |
| `usage-description-crosscheck` | 5.1.1 | Calls that ask for a permission (location authorization, `CNContactStore`, camera capture or a camera image picker, microphone input, saving to Photos) without their `NS…UsageDescription` purpose string, and empty purpose strings. A framework import alone, `ContactsUI`, a photos-only picker and audio playback need none |
| `att-usage` | 5.1.2 | App Tracking Transparency without its purpose string |
| `competitor-mentions` | 2.3.10 | Other platforms or competitors named in the metadata |
| `metadata-char-limits` | 2.3.7 | Name, subtitle, keywords or promotional text over the App Store limits |
| `locale-metadata-parity` | 2.3 | Locales missing metadata files the primary locale has |
| `screenshots-per-locale` | 2.3.3 | Empty or missing screenshot folders |
| `screenshot-dimensions` | 2.3.3 | Screenshots that are not PNG/JPEG or not an accepted size |
| `trial-disclosure` | 3.1.2 | Free-trial wording without the trial disclosure string. This and the next three checks run only for auto-renewable subscriptions: a subscription API or SDK (`.autoRenewable`, `SubscriptionStoreView`, `subscriptionPeriod`, RevenueCat paywalls…), a subscription group in a `.storekit` file, or a paywall or subscription view. Consumables and one-time purchases alone don't turn them on |
| `autorenew-disclosure` | 3.1.2 | Subscription disclosure missing, or untranslated for a store locale |
| `subscription-links-restore` | 3.1.2 | Paywall without Terms, Privacy Policy or Restore Purchases |
| `subscription-eula-metadata` | 3.1.2 | Subscriptions without a Terms of Use (EULA) link in the description |
| `private-api` | 2.5.1 | Private or deprecated API use |
| `min-functionality-nav` | 4.2 | Too little navigation for a full app |
| `screentime-justification` | Review notes | Family Controls without a justification in the review notes |
| `siwa-parity` | 4.8 | Third-party sign-in without Sign in with Apple |
| `external-purchase-link` | 3.1.1(a) | Links to buy digital goods outside the App Store |
| `tracking-sdk-no-att` | 5.1.2 | Ad or attribution SDK without the ATT prompt |
| `export-compliance` | — | `ITSAppUsesNonExemptEncryption` not set in the `Info.plist` or as `INFOPLIST_KEY_ITSAppUsesNonExemptEncryption` |
| `support-privacy-url` | 2.3 | Missing support or privacy policy URL |
| `analytics-privacyinfo-mismatch` | 5.1.1 | Analytics SDK not declared in the privacy manifest |
| `placeholder-metadata` | 2.1 | Placeholder text in the metadata |
| `thirdparty-payment-sdk` | 3.1.1 | Third-party payment SDKs |
| `ugc-no-moderation` | 1.2 | User- or AI-generated content without report, block or moderation |
| `ats-arbitrary-loads` | 1.6 | `NSAllowsArbitraryLoads` set to true |
| `applepay-recurring-disclosure` | 4.9 | Recurring Apple Pay payments |
| `custom-review-prompt` | 5.6.1 | Review links without the system review prompt |
| `misleading-marketing` | 2.3.1 | Virus-scanner, speed-booster and similar claims |
| `kids-wording` | 2.3.8 | "For kids" wording outside the Kids Category |
| `keyboard-full-access` | 4.4.1 | Keyboard extensions that request full access |
| `health-icloud-sync` | 5.1.3 | HealthKit data with an iCloud sync path |
| `vpn-networkextension` | 5.4 | VPN apps built on NetworkExtension |
| `demo-account` | 2.1 | Sign-in without demo account notes |
| `executable-code-download` | 2.5.2 | Code downloaded and executed at runtime |
| `background-modes-unused` | 2.5.4 | Background modes with no matching API use in the app's Swift; with `--code-rules` and a `backgroundModes` section in `capabilities.yaml`, a React Native, Expo or Flutter app with an iOS folder also counts the packages, pods and signals listed for each mode, and that answer replaces the Swift-only one |
| `crypto-wallet-mining` | 3.1.5 | Crypto wallet, exchange or mining SDKs |
| `webview-wrapper` | 4.2 | A web view wrapped in very few Swift files |
| `remote-desktop` | 4.2.7 | Remote desktop or host mirroring |
| `safari-extension` | 4.4.2 | Safari content blockers and web extensions |
| `account-no-delete` | 5.1.1(v) | Account creation without in-app account deletion |
| `kids-ads-analytics` | 5.1.4 | Child-audience metadata with an ads or analytics SDK |
| `realmoney-gambling` | 5.3.4 | Real-money gambling language in the metadata |
| `mdm` | 5.5 | Mobile Device Management |
| `permission-priming-cta` | 5.1.1(iv) | Pre-permission buttons that push the user to allow ("Allow and continue") |
| `paywall-trial-emphasis` | 3.1.2 | Trial-first purchase buttons and free-trial toggles |
| `metadata-pricing-language` | 2.3.7 | "Free", "% off" or prices in the app name or subtitle |
| `generic-purpose-string` | 5.1.1(ii) | Very short or boilerplate purpose strings |
| `ai-provider-consent` | 5.1.1 | An AI provider's API without a user-facing string naming the provider. With `--path`, also an AI provider's endpoint in the built app with no text that names the provider next to a consent or data-sharing word |
| `paywall-urgency` | 3.1.2 | Urgency copy and countdown timers on the paywall |
| `rating-sentiment-filter` | 5.6.1 | "Enjoying the app?" before the rating prompt |
| `forced-login` | 5.1.1(v) | Login with no skip or guest path |
| `push-marketing-optout` | 4.5.4 / 4.5.3 | Marketing push without an opt-out; Live Activities next to marketing push |
| `xcode-sdk-requirement` | 2.1 | Not checked from source: the SDK an app is built with is known only from the built app (`DTSDKName`, `DTXcode`), which `artifact-sdk` judges with `--path` and which then resolves this record. The record names the SDK App Store Connect requires now and from an announced date (see `sdkRequirements` in the [config](#config-compliance-json)) and, as information only, the Xcode the repository points to: the one the project was last upgraded in when it is already the required or announced one (`LastUpgradeCheck`; an older value, `objectVersion` and `compatibilityVersion` say nothing about the build and are not used), and the Xcode a `.xcode-version` file, an `eas.json` build image or a CI configuration (GitHub Actions, Bitrise, Codemagic, CircleCI, GitLab, Azure Pipelines, fastlane) selects |
| `saturated-category` | 4.3 | A category Apple names as saturated in the name, subtitle or keywords |
| `ipv4-literal` | 2.5.5 | IPv4-only socket APIs and hardcoded IPv4 addresses |
| `release-notes-specificity` | 2.3.12 | Empty, placeholder or copied release notes |
| `device-restart-instructions` | 2.4.4 | Strings telling the user to restart the device or change Settings |
| `browser-engine` | 2.5.6 | Non-WebKit browser engines, and `UIWebView` |
| `intent-handler-parity` | 2.5.11 | SiriKit intents declared without a handler, or the reverse |
| `call-filter-controls` | 2.5.12 | Call or message filtering without visible blocking controls |
| `face-authentication` | 2.5.13 | Face recognition used for login without LocalAuthentication |
| `document-browser-access` | 2.5.15 | A custom file browser instead of the system document picker |
| `extension-bundle-parity` | 2.5.16 | Extension bundle ids that don't share the app's prefix |
| `matter-extension` | 2.5.17 | Matter setup without a MatterSupport extension |
| `extension-advertising` | 2.5.18 | Ad or attribution SDKs imported by extension code |
| `ar-integration-depth` | 4.2.1 | ARKit confined to a single screen |
| `companion-app-required` | 4.2.3 | "Install the other app to continue" with app-query schemes |
| `game-center-id-sharing` | 4.5.5 | Game Center player ids next to network or analytics code |
| `metadata-emoji` | 4.5.6 | Asset names that suggest embedded Apple emoji artwork |
| `miniapp-native-bridge` | 4.7.2 | Remote JavaScript bridged to sensitive native APIs |
| `apple-endorsement-claims` | 5.2.4 | "Featured by Apple"-style claims in the metadata |
| `review-mode` | 2.5.19 | Review-mode switches, App Store build flags, date-based unlocks and obfuscation. With `--code-rules`, a warning of the code checker replaces this search's own |
| `shared-location-descriptor` | 2.3.6 | Location sharing that needs the Shared Location age-rating answer |
| `dating-age-descriptor` | 2.3.6 | Dating or companion wording that needs the Dating age-rating answer |
| `on-demand-resources` | 2.1 | On-Demand Resources, which new apps can't use from early 2027 |
| `required-device-capabilities` | 2.4.1 | `UIRequiredDeviceCapabilities` entries that narrow the device set |
| `review-notes-completeness` | 2.1 | Review notes missing AI services, an expired subscription account or an account type |
| `modular-checks-not-audited` | — | The checks above that could not run, and why (not audited) |
| `metadata-emoji-icon-not-audited` | 4.5.6 | Apple emoji artwork in app icon pixels requires visual review (coverage gap, not audited) |
| `source-inputs-not-audited` | — | Source files skipped as unreadable or oversized during static guideline checks (coverage gap, not audited) |
| `artifact-entitlements` | 2.1 | Built app: signed entitlements that don't match `Info.plist`, the binary or the embedded provisioning profile |
| `artifact-reason-api` | 5.1.1 | Built app: Required Reason API symbols or ObjC selectors/classes without an approved reason in that bundle's privacy manifest |
| `artifact-private-api` | 2.5.1 | Built app: binaries (including standalone `.dylib`s) linking a private Apple framework or referencing `UIWebView` (rejected at upload, ITMS-90809); warns on `task_for_pid`, private ObjC classes and selectors, and the deprecated `UIAlertView`, `UIActionSheet` and `NSURLConnection` |
| `artifact-url-schemes` | 2.5.1 | Built app: jailbreak-store or malformed `LSApplicationQueriesSchemes` entries |
| `artifact-ats` | 1.6 | Built app: App Transport Security exceptions |
| `artifact-sdk` | 2.1 | Built app: the SDK it was built with (`DTSDKName`) against the SDK App Store Connect requires. FAIL when App Store Connect refuses it today (ITMS-90725), WARN when an announced step will refuse it ("built with the iOS 26.2 SDK; starting April 2027, uploads must be built with the iOS 27 SDK"), else PASS. Also `MinimumOSVersion` above the build SDK, or either one missing |
| `artifact-embedded-sdk` | 5.1.1 | Built app: embedded frameworks without a privacy manifest or a valid signature. With `commonly-used-sdks.yaml` in the code rules, an SDK on Apple's list without its manifest (in its framework, or for a statically linked SDK in its resource bundle, such as `FirebaseCore_Privacy.bundle`) or with a signature that does not verify makes it a FAIL (ITMS-91061); other frameworks stay "needs a look" |
| `artifact-executable-loading` | 2.5.2 | Built app: `dlopen` with a remote `.dylib` / `.framework` / `.bundle` URL, JavaScriptCore with a remote `.js` URL, loading a Mach-O image from memory, or a hot-patching framework (`JSPatch`, `Rollout`, `DynamicCocoa`, or the `JPEngine` / `wax_start` symbols) |
| `artifact-debug` | 2.1 | Built app: `.DS_Store`, `debug.log`, stray profiles, test bundles or `get-task-allow` |
| `artifact-apple-font` | 2.1 | Built app: font files anywhere in the bundle that hold a font Apple designs, read the same way as `apple-font-bundled` (with `apple-fonts.yaml`, also where Apple's platforms offer each font): WARN before 2027-10-01, FAIL from then (ITMS-91182). Fonts compiled into `Assets.car` can't be read here; `apple-font-bundled` reads them in the project |
| `meta-age-rating` | 2.3.6 | `--metadata`: age rating questions answered (`--app-store-connect` only) |
| `meta-review-notes` | 2.1 | `--metadata`: App Review notes |
| `meta-demo-account` | 2.1 | `--metadata`: demo account name and password, when a login is required or either is set |
| `meta-iap-review-notes` | 2.1 | `--metadata`: a review note on every in-app purchase and subscription (`--app-store-connect` only) |
| `meta-iap-screenshot` | 2.1 | `--metadata`: a review screenshot on every in-app purchase and subscription (`--app-store-connect` only) |
| `meta-privacy-url` | 5.1.1 | `--metadata`: a well-formed privacy policy URL in every locale |
| `meta-support-url` | 1.5 | `--metadata`: a well-formed support URL in every locale |
| `meta-category` | 2.3.5 | `--metadata`: primary category set |
| `meta-price` | 3.1.1 | `--metadata`: price schedule with a base territory and a price (`--app-store-connect` only) |
| `meta-storefront` | 2.1 | `--metadata`: available in at least one storefront (`--app-store-connect` only) |
| `meta-screenshots` | 2.3.3 | `--metadata`: at least one store screenshot |
| `purpose-string-empty` | 5.1.1 | Built app: `NS…UsageDescription` texts shorter than 4 characters, placeholders (`TODO`, `TBD`, `test`, `lorem…`, dots or dashes) or unexpanded `$(…)` build settings |
| `banned-content-terms` | 1.1 | Built app and `--metadata`: the words of the rulebook's `banned-content-terms` rule in the app's text, or in the listing's name, subtitle, keywords, description, promotional text and what's new. Needs a rulebook |
| `ota-updates-enabled` | 2.5.2 | Built app: Expo updates switched on (`EXUpdatesEnabled` with an `EXUpdatesURL`), a `CodePushDeploymentKey`, or Shorebird's `shorebird.yaml` |
| `remote-feature-switch` | 2.3.1 | Built app: a remote-config SDK (Firebase Remote Config, LaunchDarkly, Statsig, Optimizely, GrowthBook, ConfigCat, Unleash, CloudBees) that can change the app after review; with `--code-rules`, also the source side (see [the code checks](#react-native-expo-and-flutter-code-checks)) |
| `debug-menu-in-prod` | 2.3.1 | Built app: `FLEXManager`, "Debug Menu" or "Debug Settings" in the app's text; with `--code-rules`, also the source side |
| `eula-link-missing` | 3.1.2 | `--app-store-connect`: an app with subscriptions, no custom EULA, and no description that links the Terms of Use |
| `third-party-ai-brand-in-metadata` | 4.1 | `--metadata`: the words of the rulebook's `third-party-ai-brand-in-metadata` rule (OpenAI, ChatGPT, Gemini…) in the listing text. Needs a rulebook |
| `open-issue-on-app` | 2.1 | `--app-store-connect`: review submissions App Review left in "unresolved issues" |
| `redeem-code-outside-iap` | 3.1.1 | `--code-rules`: a redeem or promo code path outside in-app purchase. See [the code checks](#react-native-expo-and-flutter-code-checks) |
| `paywall-close-delayed` | 3.1.2 | `--code-rules`: a paywall close button that is delayed, hidden or missing |
| `purchase-without-deliberate-tap` | 3.1.2 | `--code-rules`: a purchase on touch-down or on a product-row tap |
| `rating-page-without-action` | 5.6.1 | `--code-rules`: the store's write-review page opened without the person asking |
| `rating-prompt-first-session` | 5.6.3 | `--code-rules`: the rating prompt in onboarding or the first session |
| `credentials-to-third-parties` | 5.1.2 | `--code-rules`: a credential in an analytics event |
| `paywall-price-prominence` | 3.1.2(c) | `--code-rules`: a countdown or fixed discount on a paywall (needs a look) |
| `purchase-prompt-after-decline` | 5.6 | `--code-rules`: a closed paywall leading to another (needs a look) |
| `config-push-development` | 2.1 | `--code-rules`: the release entitlements say `aps-environment` development. See [the build configuration checks](#build-configuration-checks) |
| `config-version-mismatch` | 2.1 | `--code-rules` and `--app-version`: the project's version is lower than the one submitted, or its build number is 0 |
| `config-expo-default-permission-text` | 5.1.1 | `--code-rules`, Expo: a package that writes Expo's generic purpose text |
| `config-ats-unused-exception` | 2.1 | `--code-rules`: an ATS exception domain no source file names |
| `config-remote-keys-unread` | 2.3.1 | `--code-rules`: shipped switch-like Remote Config keys no code reads |
| `config-ad-attribution` | 5.1.2 | `--code-rules`: Google's on-device conversion measurement linked |
| `config-ipad-native` | 2.4.1 | `--code-rules`: paywalls App Review may test on an iPad, natively or in compatibility mode |
| `config-apple-branding-purchase` | 5.2.5 | `--code-rules`: Apple's name used as a seal next to purchases |
| `config-background-audio-unused` | 2.5.4 | `--code-rules`: background audio declared and no code plays in the background |
| `credentials-in-history` | 1.6 | gitleaks installed, or `--gitleaks-report`: credentials gitleaks found in the git history. See [Credentials in the git history](#credentials-in-the-git-history) |

### Built-app checks

`--path` reads a built app without running it. An `.xcarchive` must hold exactly one app; an `.ipa` must hold exactly one `Payload/*.app` and is unpacked into a private temporary directory (at most 10,000 members, 1 GB in total and 512 MB per member; members that point outside the app are refused) that is deleted afterwards. The app, its extensions, App Clips, embedded frameworks, and standalone `.dylib` files under `Frameworks/` are each inspected, including Mach-O `__TEXT` string and Objective-C selector/class sections and the CMS signature of `embedded.mobileprovision`.

Code signatures are checked natively, the way `codesign --verify --strict` checks them, so the checks run the same on Linux:

- Every code page and bound item (`Info.plist`, resources, requirements, entitlements) must match the signature's hashes, and every sealed resource must be present and unchanged.
- The CMS signature must be a valid signature over the CodeDirectory by the certificate it names, and must bind every CodeDirectory.
- The certificate chain is built to Apple's root certificates, which are bundled (Apple Root CA, G2 and G3). Certificates must be valid at the signing time the signature records.
- The designated requirement is evaluated: identifier, `anchor apple` and `anchor apple generic`, certificate fields and extensions, `Info.plist` keys, entitlements, cdhash and platform, combined with and, or and not. A clause it can't evaluate (for example `notarized`) leaves the signature neither passed nor failed, so the dependent checks are reported as not audited. Ad-hoc signatures are held to their cdhash.
- Revocation: each distinct signing certificate whose chain ends at an Apple root is checked with its OCSP responder. Only Apple's responders (`*.apple.com`) are asked, with a 10-second timeout; a certificate that doesn't chain to Apple is never looked up, so a self-signed app can't make the tool send requests to an address it chose. When the responder can't decide and App Store Connect credentials are set, the certificate's serial is looked up among the account's certificates. A revoked certificate invalidates the signature. A lookup that can't decide is printed as a notice and doesn't change the result.

Entitlements are only trusted from a signature that checks out. A provisioning profile grants a list entitlement it leaves open as one wildcard string (associated domains `*`, iCloud services `*`, container identifiers `iCloud.*`), so each signed value only has to match that pattern. Malformed binaries and archives (out-of-range ZIP64 or fat64 offsets, members of 2 GB or more, impossible code-signature page sizes) are reported as unreadable or invalid instead of stopping the run.

The built-app text checks (`purpose-string-empty`, `banned-content-terms`, `ota-updates-enabled`, `remote-feature-switch`, `debug-menu-in-prod` and the built-app side of `ai-provider-consent`) read the app's `Info.plist`, `Expo.plist`, its frameworks, every `.strings`, `.stringsdict`, `.plist`, `.json`, `.js`, `.txt`, `.html` and `.xcstrings` file (binary property lists are decoded), its JavaScript bundles (as text, or as printable strings when they are Hermes bytecode) and the printable strings of the app's executable and of Flutter's `App.framework/App`. Files over 150 MB are skipped. They look for strings, so a hit is a reason to look, not proof.

Built-app findings are warnings at most: they mark what needs a person's look, unless a rulebook rule of the same id is `block` (see [Rulebook](#rulebook)). The exceptions are `artifact-sdk` below the SDK App Store Connect requires today, `artifact-embedded-sdk` for an SDK on Apple's commonly used list without its manifest or signature, and `artifact-apple-font` from 2027-10-01: the upload is refused, so they are a FAIL. A check that could not run is reported as not audited. When `--source` and `--path` run together and the built app's bundle identifier is one the project declares (`PRODUCT_BUNDLE_IDENTIFIER` in a `.pbxproj`, or a literal `CFBundleIdentifier` in its Info.plist), built-app checks resolve the source findings they disprove, recording `resolved_by` in the report: `private-api` when `artifact-private-api` passes, `ats-arbitrary-loads` when `artifact-ats` passes, and `xcode-sdk-requirement` whenever the built app's SDK can be read (`artifact-sdk` then carries the verdict). Privacy manifest findings are not resolved this way. When the bundle identifiers do not match, or the project declares none, nothing is resolved and a notice says so.

### Runtime checks

`--simulator-app` runs a simulator `.app` and reports what it observed. Build one with [`appitool build ios --simulator`](/commands/build#simulator-builds); the runtime checks and the built-app checks of an ad hoc or App Store build (`--path`) can run together into one report:

```bash
appitool build ios -d adhoc
appitool build ios --simulator
appitool compliance check --path MyApp.ipa --simulator-app MyApp.app -o report.md
```

The run creates an iPhone simulator on the newest iOS runtime, installs the app and launches it `--repeats` times (3 by default), each time on a freshly erased device with the same status bar and every privacy permission reset. Nothing is built, and only the simulators the run created are erased or deleted; they are deleted when it ends (an interrupted run may leave one named `appitool-compliance-…`, which `xcrun simctl delete` removes). Screenshots, logs, accessibility trees (with email addresses redacted) and a `transcript.txt` of the observations are written to `~/.appitool/ios/<bundle id>/compliance-runtime/<timestamp>/`.

| Check | Guideline | What it observes |
|:---|:---|:---|
| `dyn-install` | setup | The app installs on the simulator. |
| `dyn-launch` | 2.1 | After each launch: the process is alive, the screenshot isn't one flat colour, the log shows no crash, and the accessibility tree has content. |
| `dyn-first-screen` | 2.1 | A screenshot with content while the process is alive, after the observation window. |
| `dyn-dark-mode`, `dyn-dynamic-type` | 4.0 | In dark mode and at the largest accessibility text size: labelled views outside the screen, with an empty frame, or overlapping another by more than half. |
| `dyn-ipad-layout` | 2.4.1 | The same on an iPad simulator, with `--ipad` and an app that lists the iPad in `UIDeviceFamily`. |
| `dyn-hosts-contacted` | 5.1.2 | Hosts from the app's CFNetwork diagnostics; known ad and attribution hosts must be in `NSPrivacyTrackingDomains`. |
| `dyn-shipped-bundle` | 5.1.1 | Each purpose string in the app's Info.plist, purpose strings the project declares but the app lacks, and the keys that differ. |
| `dyn-shipped-sdk` | 2.1 | The SDK the app was built with (`DTSDKName`, else `DTXcode`) meets the SDK App Store Connect requires now and every announced step; a finding names the step it misses. |
| `dyn-shipped-links` | 2.5.1 | Frameworks linked from `/System/Library/PrivateFrameworks`. |
| `dyn-cpu-idle` | 2.4.2 | The app's CPU use after 20 idle seconds: three samples, and a median above 40% of a core is a warning. |
| `dyn-capture-indicator` | 2.5.14 | For an app that links ReplayKit or AVFoundation: after a tap on **Start recording** or **Record video**, a new recording label in the app and the recording indicator in the status bar. |
| `dyn-musickit-auth` | 4.5.2 | For an app that links MusicKit: the Apple Music alert after a tap on **Play music** or **Open Apple Music library**. |
| `dyn-miniapp-index`, `dyn-miniapp-rating-label` | 4.7.4, 4.7.5 | For a project whose source hosts web content that calls back into native code: a mini-app directory (opened with **Browse mini apps**, **Open mini apps** or **Mini apps**), and an age rating label on each fully visible entry. |
| `dyn-location-timing` | 5.1.5 | For an app with an `NSLocation…UsageDescription`: a location alert over the app before any tap is a warning; one after **Use my location** or **Find nearby** passes. |
| `dyn-demo-login` | 2.1 | With `--demo-login`: the demo account signs in. |

The three shipped-bundle checks read the `.app` without running it, so they also run on Linux; the others need macOS with Xcode, and the accessibility tree and layout checks need [Maestro](https://maestro.dev). A launch check concludes only when every launch agrees and there were at least three: a FINDING needs every launch to fail, and anything mixed is reported as not audited with its counts. A React Native Debug build without an embedded `main.jsbundle` needs Metro running, or the launches are skipped. Flutter and Kotlin Multiplatform apps expose no accessibility tree, so their layout checks are skipped.

The idle CPU, capture, music, mini-app and location checks run after each passing launch. Each applies only when the app has the feature, and taps nothing but the fixed labels in the table, and only while the screen is still the one the launch showed and belongs to the app. They report only when all three or more launches agree on a complete observation; a missing alert or indicator is never read as proof that it is missing, so those checks only ever pass or stay not audited.

#### Demo sign-in

`--demo-login` signs in to the app with the demo account App Review will use, on its own freshly erased launches after every other check. It reads the `demoLogin` section of the config (`--config`, or `.compliance.json` in the scanned project) and the password from `APPLE_REVIEW_DEMO_PASSWORD`:

| Key | Default | Meaning |
|:---|:---|:---|
| `user` | — | The demo account's user name. |
| `successText` | — | Text that only shows once the sign-in succeeded. |
| `failureText` | — | Text that only shows when the sign-in was rejected. |
| `environment` | — | `test` or `sandbox`, to confirm the account is not a production one. Anything else stops the run. |
| `userField`, `passwordField`, `submit` | `Email`, `Password`, `Sign In` | The labels of the user name field, the password field and the submit button. |

Each attempt starts only when the three controls are on screen, types the user name and password with Maestro and taps the submit button, then looks for the success or failure text. The password is passed to Maestro in its environment only: it is never written to the flow, the transcript, the report or the run folder, and Maestro's own debug output is deleted after each attempt. Seeing the failure text on every attempt is a warning; seeing the success text on every attempt is a pass.

#### Hand-driven checks

Some checks need someone to decide which screen is the paywall or which button asks for a permission, so the simulator run doesn't make them. Drive them on a simulator with [Maestro](https://maestro.dev) (by hand or with an agent), write one line per result, and pass the file with `--runtime-transcript`:

```text
DYNAMIC-PASS: 3.1.2 [dyn-paywall-visible] — paywall shown after onboarding with price and period
DYNAMIC-FINDING: 3.1.2 [dyn-restore-tap] — Restore did nothing
DYNAMIC-PASS: 5.1.1(ii) [dyn-permission-prompt:NSCameraUsageDescription] — camera prompt shown with the declared text
DYNAMIC-SKIP: 2.3.3 [dyn-screenshot-parity] — no store screenshots to compare
```

| Check | What it records |
|:---|:---|
| `dyn-paywall-visible` | The paywall is reachable and shows its price and terms. |
| `dyn-restore-tap` | Restore Purchases does something when tapped. |
| `dyn-permission-prompt:<key>` | The OS prompt for that purpose string appears, with the declared text, when the feature is used. |
| `dyn-demo-login` | The demo account signs in (the same check as `--demo-login`). |
| `dyn-screenshot-parity` | The store screenshots match what the app shows. |

Only lines that start a line with `DYNAMIC-PASS:`, `DYNAMIC-FINDING:` or `DYNAMIC-SKIP:` and name one of these checks are read; other text is ignored, and a line for a check the simulator run makes itself is ignored with a notice, so a transcript can't stand in for an observation the run didn't make. A FINDING is a warning. The lines are folded into the source findings like the others: a passing `dyn-demo-login` resolves `demo-account`, a passing `dyn-permission-prompt:<key>` resolves `usage-description-crosscheck` for that key, and `dyn-restore-tap` only turns a `subscription-links-restore` FAIL into a WARN.

Runtime findings are warnings at most. When the app's bundle identifier is one the project declares, they are folded into the source findings they test: a purpose string present in the app resolves `usage-description-crosscheck` and `att-usage` for that key, but only for a Release build (the app's folder is `Release-iphonesimulator`); on a Debug build a FAIL becomes a WARN instead. `dyn-shipped-sdk` is reported on its own: the source `xcode-sdk-requirement` record is not checked, so there is nothing to fold it into. `dyn-shipped-links` only tests linkage, so it turns a `private-api` FAIL into a WARN and never resolves it. A runtime warning confirms the source finding. Without `--simulator-app`, the report has a `runtime-not-audited` record.

### Store listing review

`--metadata` checks that the parts of the listing App Review reads first are filled in, from the [store assets folder](#store-listing-and-screenshots). A filled-in field is reported as a warning that says "present, unverified": only a person can tell whether the notes help the reviewer or the demo account works. Like the built-app checks, these findings are warnings at most.

From the folder, the review reads `metadata/review_notes.txt`, `metadata/review_demo_account_name.txt`, `metadata/review_demo_account_required.txt`, `metadata/primary_category.txt`, each locale's `privacy_policy_url.txt` and `support_url.txt`, and the `<locale>/<display type>/` screenshot folders. The demo account password is never stored in the folder, so the review only checks that `APPLE_REVIEW_DEMO_PASSWORD` is set. Age rating, in-app purchase review notes and screenshots, price and storefronts live only in App Store Connect, so from the folder they are reported as not audited.

From the folder, `banned-content-terms` and `third-party-ai-brand-in-metadata` read each locale's `name.txt`, `subtitle.txt`, `keywords.txt`, `description.txt`, `promotional_text.txt` and `whats_new.txt`, with the word lists of the rulebook's rules of those ids; without a rulebook they are not audited. Hits are grouped per field, with the locales (en-US first), the words found and one example. `eula-link-missing` and `open-issue-on-app` need App Store Connect.

`--app-store-connect` reads the listing from App Store Connect instead, and the folder is not used for these checks. It needs the App Store Connect API key and only sends GET requests. The app is `--app-id`, else the app with `-b`/`--bundle-id` (or `APPLE_BUNDLE_ID`); the version is `--app-version`, else the editable version, else the newest, as in `apple metadata`. When `--app-version` is not in App Store Connect (the build was made before the version was created, or the version was renumbered after a rejection), the version it would pick without `--app-version` is read instead, and the findings of the checks that read the version (`eula-link-missing`, the two word lists and `meta-demo-account`) say which version was checked. When that version is live, its listing can only change with a new version, so those findings never fail: a `block` rulebook rule marks them high risk instead. It reads the version's App Review details and localizations (support URLs, description, keywords, promotional text, what's new, screenshots), the app info (age rating, name, subtitle, privacy policy URLs, primary category), every in-app purchase and subscription, the subscription groups, the custom EULA, review submissions with unresolved issues, the price schedule and the territory availability.

`eula-link-missing` passes when the app has no subscription group or a custom EULA. Otherwise some locale's description must link the Terms of Use: a "terms", "EULA", "user agreement" or "license agreement" phrase up to 120 characters before a link, or a link whose path names terms, EULA, legal or agreement (Apple's standard EULA counts). A link may leave out the scheme (`example.com/terms`).

`meta-demo-account` follows `login` in `.compliance.json`: with `required`, a missing demo account name or password is a failure, and so is a filled-in demo account without "Sign-in required" ticked; with `optional` or `none`, no demo account is needed. Without `login`, a login the built app suggests (`--path`: a "Forgot password" text, or a sign-in SDK such as GoogleSignIn, AppAuth, Auth0, Supabase or AWS Cognito) makes a missing demo account a warning that asks you to set `login`. Review notes that say no login is needed ("no login", "without an account", "login is optional") also satisfy the check. A request that fails turns only its own checks into not audited, with the reason. Of the demo account password, only whether one is set is kept.

`--check-urls` sends one HEAD request to each privacy policy and support URL and counts 2xx and 3xx answers as reachable. A URL is only requested when its host resolves to public addresses: loopback, private, link-local, shared, multicast and reserved addresses are refused, for the URL and for every redirect. No cookies, credentials or system proxy are used.

### Slack summary

`--slack` posts a short summary to Slack through the same settings as [`appitool slack`](/commands/slack): `SLACK_BOT_TOKEN` and `SLACK_CHANNEL` when the token is set, otherwise the `SLACK_URL` incoming webhook. A missing destination stops the run before it scans anything.

The summary holds the verdict, the counts of failures, warnings and checks not audited, each blocking finding (up to 10) with its rule id and guideline, the checks that could not run, and the rulebook line when a rulebook was used. No report file is attached or uploaded; write one with `-o` and share it yourself if needed.

By default only a RED verdict posts. `--slack-on yellow` also posts YELLOW, and `--slack-on always` posts every run. A run that stops before it has a verdict (a clone that fails, an unreadable built app) always posts, with the reason. A post that fails is reported in the console and does not change the exit code.

Text that comes from the scanned project, the findings or the rulebook is escaped, and the message is sent with Slack's link parsing off, so it cannot mention anyone, form a link or unfurl a URL.



**`.compliance-ignore`** at the project root, one entry per line (`#` starts a comment):

```text
account-no-delete                # a rule id: suppressed everywhere
ats-arbitrary-loads ios/Legacy/  # a rule id and a path glob: suppressed under that path
vendor/                          # a path glob: left out of the scan
store-listing-not-audited        # a not-audited record: acknowledged, still counted as not audited
```

**Inline**, in a comment on the flagged line or the line above (`//`, `#` or `<!--`):

```swift
let alert = UIAlertView(title: title, message: nil, delegate: nil, cancelButtonTitle: "OK") // compliance:ignore private-api
```

A marker names one rule; a bare `compliance:ignore` suppresses every rule on that line. Suppressed findings stay in the JSON report with `"suppressed": true` and are counted in `summary.suppressed`.

### Waivers

A waiver accepts a known failure or warning for a short time, with a reason and the person who approved it, so that `--fail-on red` passes until the fix ships. Unlike a suppression it expires, and the report keeps showing it under **Waived**.

Waivers live in `.app-review/waivers.yml` (or `waivers.yaml`, or `waivers.json`) at the project root:

```yaml
- rule: private-api                # an appitool rule id or a rulebook rule id
  reason: Removed in 2.4, which ships Monday
  approved_by: lead@example.com
  expires: 2026-12-20              # YYYY-MM-DD, in force through that day
```

A waiver applies to every live failure and warning of its rule, matched by the finding's rule id or by the id of the rulebook rule it answers to. A waived finding leaves the verdict and is counted in `summary.waived` instead of failures or warnings. Suppressed findings are not waived.

An entry is not applied, and a notice and the report say why, when it misses `rule`, `reason`, `approved_by` or `expires`, when `approved_by` is not an email, when `expires` is not a date, has passed, or is more than `waivers.maxDays` days out (30 unless the config says otherwise), or when `APPITOOL_WAIVER_APPROVERS` is set (comma-separated emails, compared without case) and does not list the approver. Without that variable, any email approves. A file that is not a list, or not valid YAML or JSON, is reported the same way.

### Examples

```bash
# Scan the current repository and write a Markdown report
appitool compliance check -o report.md

# Check a built IPA on its own
appitool compliance check --path build/MyApp.ipa -o report.md

# The same, offline (no revocation lookups)
appitool compliance check --path build/MyApp.ipa --no-revocation

# Run the app on the iOS Simulator and check it with the repository
appitool build ios --simulator
appitool compliance check --simulator-app ~/.appitool/ios/com.example.app/derivedData/Build/Products/Release-iphonesimulator/MyApp.app -o report.md

# The same, and sign in with the demo account (demoLogin in .compliance.json, APPLE_REVIEW_DEMO_PASSWORD in .env)
appitool compliance check --simulator-app MyApp.app --demo-login -o report.md

# Add the checks driven by hand on the simulator
appitool compliance check --simulator-app MyApp.app --runtime-transcript hand-checks.txt -o report.md

# Check the repository and its archive into one report
appitool compliance check --source . --path build/MyApp.xcarchive -o report.json

# Also review the store listing and check its URLs
appitool apple metadata download && appitool apple assets download
appitool compliance check --metadata --check-urls -o report.md

# Review the listing as it is in App Store Connect right now
appitool compliance check --app-store-connect --app-version 1.2.0 -o report.md

# Check only what the rulebook names, and fail CI on RED (waivers in .app-review/waivers.yml still apply)
appitool compliance check --rulebook ../rules/rulebook --rulebook-only --fail-on red

# Rulebook and code rules straight from a GitHub repository, pinned to a tag
appitool compliance check \
  --rulebook https://github.com/org/compliance-rules/tree/v1.4.0/rulebook \
  --code-rules https://github.com/org/compliance-rules/tree/v1.4.0/code-rules

# Scan a remote repository and fail CI on RED
appitool compliance check --source https://github.com/example/app.git --fail-on red

# Print JSON to stdout, leaving generated code out of the scan
appitool compliance check --format json --exclude Generated,Legacy

# Run the project's custom rules from another file
appitool compliance check --rules ci/compliance-rules.json -o report.md

# Accept today's findings, then report only new ones
appitool compliance check --save-baseline compliance-baseline.json
appitool compliance check --baseline compliance-baseline.json -o report.md

# Add the semantic review answers to the report
appitool compliance check --review-answers review-run/review-answers.json -o report.md

# Report credentials committed anywhere in the git history from a gitleaks report made in CI
appitool compliance check --gitleaks-report gitleaks.json -o report.md

# Post to Slack when the verdict is YELLOW or RED
appitool compliance check --slack --slack-on yellow --fail-on red

# Check a React Native, Expo or Flutter app's TypeScript and Dart too
appitool compliance check --code-rules ../rules/code-rules -o report.md

# The same, and compare the project's version with the one being submitted
appitool compliance check --code-rules ../rules/code-rules --app-version 2.4.0 -o report.md
```

---

## `appitool compliance review`

Prepares the semantic review: the App Store checks that a scan can't judge, such as whether the listing promises features the app doesn't have, whether purpose strings explain the benefit, or whether the app calls itself a beta. There are 56 checks, each with a question, the guideline it comes from and a procedure.

By default nothing is sent anywhere. The command scans the project (for the store assets layout and the live findings), then writes two files to the run folder:

- **`review-prompt.md`**: the instructions, the outcomes, the answer format, the scan's live findings to deepen, and every check with its procedure.
- **`review-bundle.json`**: a redacted extract of the project for the reviewer to start from: store listing text, property lists and entitlements, privacy manifests, dependency lock files, string files, then Swift and Objective-C source. Each file is cut to 8,000 characters, with 120 files and 200,000 characters in all; files over 256 KB are left out. Folders named `Tests`, `UITests`, `Fixtures` or `eval`, and hidden folders, are skipped. Every file left out or cut is listed in the bundle's `gaps`. Private keys, the values of `password`, `secret`, `token` and `api_key` assignments, and property list values under keys that name a password, secret or API key are replaced with `[REDACTED]`. Redaction is best effort, so look at the bundle before you send it anywhere.

Give the prompt to an agent that can read the project, such as Claude Code. It answers each check with evidence and writes `review-answers.json` to the run folder. Then add the answers to the report:

```bash
appitool compliance review
# In Claude Code: "Follow ~/.appitool/ios/<bundle id>/compliance-review/<timestamp>/review-prompt.md"
appitool compliance check --review-answers ~/.appitool/ios/<bundle id>/compliance-review/<timestamp>/review-answers.json -o report.md
```

### Sending it to a model

With `--send`, the command sends the review to a model over its API and writes `review-answers.json` itself. The key is read only from the environment, never from a flag.

| Provider | Key | Default model | Default endpoint |
|:---|:---|:---|:---|
| `anthropic` (default) | `ANTHROPIC_API_KEY` | `claude-opus-5-5` | `https://api.anthropic.com/v1/messages` |
| `openai` | `OPENAI_API_KEY` (not needed for a server on this computer) | — (`--model` is required) | `https://api.openai.com/v1/chat/completions` |
| `typesafe` | `TYPESAFE_API_KEY` | `jev-1.13.0` | `https://api.typesafe.ai/v1/systemone` |

`anthropic` and `openai` send the prompt and the whole bundle in one request and read the answers JSON from the reply. `openai` works with any server that has an OpenAI-style chat completions endpoint, such as a local model: pass the full URL with `--endpoint`. A reply without answers JSON is saved as `review-reply.txt`.

`typesafe` asks TypeSafe's Jev model, which judges text only and returns probabilities. Each check is one request with at most 48 files (5,000 characters each, 70,000 in all). A check is asked only when that evidence is complete: nothing was left out or cut, the check needs no images or live web pages, every evidence input it lists is there, and it needs no facts the bundle can't give (storefront, age rating and the like). Every other check is skipped without a request, so on most projects only a few checks are asked. An answer counts only at 90% probability and 50% confidence or more, and a finding only with a confidently selected file.

An endpoint must be `https`, or `http` to this computer. Redirects are refused so the key never reaches another address, and the key is never written to a file. `--dry-run` writes the request to `review-request.json` (without the key) and sends nothing.

### Answers

Whoever answers, `review-answers.json` has this shape:

```json
{"version": 1, "reviewer": "claude-code", "answers": [
  {"check": "beta-language", "outcome": "finding", "summary": "Onboarding says \"public beta\".",
   "explanation": "Guideline 2.2 rejects apps presented as betas. Remove the wording before submitting.",
   "evidence": ["App/Onboarding/WelcomeView.swift:42"]}
]}
```

| Outcome | Meaning |
|:---|:---|
| `finding` | A concrete problem, with at least one evidence pointer. |
| `pass` | The subject is there and the evidence shows it is fine. |
| `not_applicable` | Enough evidence shows the subject is absent. |
| `needs_review` | Evidence is missing or conflicting, or the running app must be seen. |
| `unsupported` | The reviewer could not inspect what the check needs (images, a URL). |
| `no_signal` | No concrete concern in the reviewed scope; not a pass. Bounded checks only. |
| `skip` | A required input or context of a bounded check is missing. Bounded checks only. |
| `not_run` | No answer was given. |

25 checks are bounded: they list the evidence they read and never pass an app. `compliance check --review-answers` checks each answer against its check. An outcome the check can't give becomes `needs_review` (`skip` for a bounded check), file pointers that don't exist in the project are dropped (web links are kept as given), a finding left without one is doubted the same way, and a check without an answer is `not_run`. Unknown or repeated checks are reported as notices.

The semantic review is advisory. Its answers are reported in their own section and never change the verdict or the summary counts, and a missing or doubtful answer is never read as a pass.

### Options

| Option / Flag | Default | Description |
|:---|:---|:---|
| `--source <dir>` | Enclosing git repository, else the current directory | Project to review: a local directory. A git URL is refused; clone it first. |
| `--config <file>` | `.compliance.json` in the project | Config file. |
| `--store-assets <dir>` | As for `compliance check` | Store assets folder with `<locale>/metadata/*.txt`. |
| `-b, --bundle-id <id>` | `APPLE_BUNDLE_ID` in `.env`, else the scanned project's Xcode project (root or `ios/`), else its Expo config | Bundle identifier that locates the store assets and names the run folder. |
| `--exclude <glob>` | — | Path glob to leave out. Repeatable, or comma-separated. |
| `--include <dir>` | — | Extra directory to read alongside the project. Repeatable. |
| `-o, --output <dir>` | `~/.appitool/ios/<bundle id>/compliance-review/<timestamp>/` | Run folder for the prompt, bundle, answers and request. |
| `--send` | Off | Send the review to a model and write `review-answers.json`. |
| `--provider <anthropic\|openai\|typesafe>` | `anthropic` | With `--send`, where to send it. |
| `--model <name>` | See the table above | With `--send`, the model. |
| `--endpoint <url>` | See the table above | With `--send`, the full request URL. |
| `--dry-run` | Off | With `--send`, write `review-request.json` and send nothing. |

### Examples

```bash
# Prepare the review for an agent (nothing is sent)
appitool compliance review -o review-run

# Send it to Claude and add the answers to the report
appitool compliance review -o review-run --send
appitool compliance check --review-answers review-run/review-answers.json -o report.md

# Use a model served on this computer
appitool compliance review --send --provider openai --model qwen3 --endpoint http://localhost:11434/v1/chat/completions

# See what would be sent to TypeSafe
appitool compliance review --send --provider typesafe --dry-run
```
