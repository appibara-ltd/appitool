# `appitool build`

Compiles and packages platform binaries directly without running the full 7-stage `flow` pipeline.

## Synopsis

```bash
appitool build ios [options]
appitool build android [options]
```

---

## `appitool build ios`

Builds and packages an iOS application using `xcodebuild` (comparable to Fastlane `build_app` / `gym`).

Artifacts are written under `~/.appitool/ios/<BundleId>/build/<version>_<build>[_adhoc|_development]/` (falling back to `<yyyy_MM_dd_HH_mm>` when version or build number cannot be resolved) with DerivedData isolated in `~/.appitool/ios/<BundleId>/derivedData/` and Swift Package Manager checkouts in `~/.appitool/ios/<BundleId>/SourcePackages/` (`-clonedSourcePackagesDirPath`). `<BundleId>` is the main app bundle ID for the scheme and configuration, falling back to the main target name when it cannot be resolved.

### Options

| Option / Flag | Default / `.env` Fallback | Description |
|:---|:---|:---|
| `-d, --distribution <method>` | `appstore` | Distribution method: `adhoc`, `development`, or `appstore`. Mapped to `app-store-connect`, `release-testing`, or `debugging` export methods. |
| `--workspace-path <path>` | `XCODE_WORKSPACE` or auto-detected | Path to `.xcworkspace`. |
| `--project <path>` | `XCODE_PROJECT` or auto-detected | Path to `.xcodeproj`. |
| `-s, --scheme <name>` | `XCODE_SCHEME` or inferred | Xcode scheme to build (inferred via `xcodebuild -list -json`). |
| `-c, --configuration <name>` | `XCODE_CONFIGURATION` or `Release` | Build configuration (`Debug`, `Release`). |
| `--team-id <id>` | `APPLE_TEAM_ID` | Apple Developer Team ID. |
| `--codesigning-identity <id>` | — | Code signing identity override (e.g., `"Apple Distribution"`, `"Apple Development"`). |
| `--simulator` | `false` | Build a `.app` for the iOS Simulator (`xcodebuild build -sdk iphonesimulator`, signed to run locally) instead of an archive and IPA. Cannot be used with `--skip-build-archive` or `--skip-package-ipa`. See [Simulator builds](#simulator-builds). |
| `--simulator-signing <local\|development>` | `local` | How `--simulator` signs the app. `local` signs ad hoc; `development` signs with the Apple Development certificate in the keychain (or `--codesigning-identity`) and `--team-id`. Only with `--simulator`. |
| `--clean` | `false` | Clean build folder before building. |
| `--prebuilds` | `false` | Use the [Swift packages](/commands/prebuilds#swift-packages) and React Native libraries that [`prebuilds build`](/commands/prebuilds#appitool-prebuilds-build) compiled. Missing libraries come from [rnrepo's server](/commands/prebuilds#using-the-libraries) if it has them. Everything else is compiled with the app. Prepare them with the same `-c` (and `--flavor` on Android). |
| `--compilation-cache` | `false` | Keep Xcode's compiled files and reuse them in later builds. Needs Xcode 26 or later. See [Compilation cache](#compilation-cache). |
| `--skip-build-archive` | `false` | Skip compiling `.xcarchive` and export an IPA from the latest `.xcarchive` found under `~/.appitool/ios/<BundleId>/build/`. |
| `--skip-package-ipa` | `false` | Only compile `.xcarchive` and skip IPA packaging. |
| `--allow-provisioning-updates` | `false` | Allow `xcodebuild` to communicate with Apple Developer Portal for provisioning updates (passes `-authenticationKeyPath`, `-authenticationKeyID`, `-authenticationKeyIssuerID` automatically if `APPLE_KEY` is a file path). |
| `--manage-build-number` | `false` | Allow App Store Connect to automatically manage/increment version and build numbers during export. |
| `--silent` / `--no-silent` | `true` (`--silent`) | Suppress (`--silent`) or stream (`--no-silent`) `xcodebuild` stdout logs. |
| `--xcodebuild-formatter <cmd>` | `XCODEBUILD_FORMATTER` or `xcbeautify --renderer github-actions` | Formatter command piped from `xcodebuild` output. |

Plus [`AppleCredentialsOptions`](/commands/overview#applecredentialsoptions) (`--apple-key-id`, `--apple-issuer-id`, `--apple-key`).

### Simulator builds

`--simulator` builds the scheme for the iOS Simulator and signs it to run locally (`CODE_SIGN_IDENTITY=-`), so no certificate, provisioning profile or Apple account is needed. The ad hoc signature carries the target's entitlements, which the simulator's keychain checks: without them Firebase Auth, Sign in with Apple and other keychain users fail. It uses the same DerivedData and `SourcePackages` folders as an archive build, takes the build configuration from `-c, --configuration`, and requires exactly one `.app` in `~/.appitool/ios/<BundleId>/derivedData/Build/Products/<Configuration>-iphonesimulator/`. The app stays there, and its path is printed at the end; the folder name tells a Release build from a Debug one, and the next build replaces it. Pass it to [`compliance check --simulator-app`](/commands/compliance#runtime-checks) to run the runtime checks on it.

`--simulator-signing development` signs the app with your Apple Development certificate instead, the way an ad hoc build signs with the ad hoc certificate. The certificate must be in the keychain first, for example from `appitool match ios -t development`; the identity defaults to `Apple Development` (override it with `--codesigning-identity`), and the team comes from `--team-id` or `APPLE_TEAM_ID`. The simulator needs no provisioning profile either way, and both ways embed the entitlements, so `local` is the default because it needs no credentials.

### Prebuilt Swift packages and React Native libraries

`--prebuilds` uses the [Swift packages](/commands/prebuilds#swift-packages) of any iOS app and the libraries of React Native apps that [`prebuilds build`](/commands/prebuilds) compiled. Missing ones come from [rnrepo's server](/commands/prebuilds#using-the-libraries) if it has them, and are compiled with the app if not. A React Native app is built in a [temporary clone](/commands/prebuilds#ios-app-builds), and a native one in place, so your project and its pods don't change. The libraries must be compiled for the same [configuration](/commands/prebuilds#configurations-and-flavors). It can't be used with `--skip-build-archive`.

### Compilation cache

With `--compilation-cache`, Xcode stores the result of each file it compiles and reuses it in later builds when all inputs are the same: the source, compiler flags, and Xcode version. This covers your own code, Swift packages, and pods. The first build fills the cache. Later builds find those files even with new derived data, after `--clean`, or after switching branches. Linking, signing, asset catalogs, and scripts always run.

Without new derived data, Xcode already skips unchanged files, so the option doesn't help when you build the same code again and again.

The cache is in `~/.appitool/ios/<BundleId>/compilationCache/`. It is limited to 5 GB per app: above that, Xcode removes the oldest entries. `appitool clean --derived-data` deletes it. Nothing is written to the project.

Measured on a SwiftUI app with 78 Swift files plus Firebase, Supabase, and GRDB as packages. Release builds for the simulator, arm64 only, with new derived data each time; middle value of three runs on a Mac with 10 cores, Xcode 27.2:

| Build | Time |
|:---|:---|
| Without the option | 103 s |
| With an empty cache | 104 s |
| With a filled cache | 26 s |
| With a filled cache, after changing one file (one run) | 39 s |

The cache took 1 GB.

### Examples

```bash
# Build App Store IPA (auto-discover workspace & scheme)
appitool build ios -d appstore

# Build Ad-Hoc IPA with automatic provisioning updates and clean build
appitool build ios -d adhoc --clean --allow-provisioning-updates

# Reuse files compiled by earlier builds
appitool build ios --compilation-cache

# Reuse prebuilt Swift packages and React Native libraries
appitool prebuilds build -p ios
appitool build ios --prebuilds

# Re-export IPA from the most recent existing .xcarchive
appitool build ios -d adhoc --skip-build-archive

# Build a simulator app and run the runtime checks on it
appitool build ios --simulator -s MyApp

# Same, signed with the development certificate
appitool match ios -t development
appitool build ios --simulator --simulator-signing development -s MyApp
appitool compliance check --simulator-app ~/.appitool/ios/com.example.app/derivedData/Build/Products/Release-iphonesimulator/MyApp.app -o report.md
```

---

## `appitool build android`

Builds an Android App Bundle (`.aab`) or APK (`.apk`) using Gradle (`./gradlew`). It runs only the task of the module `app` (`:app:bundleRelease` or `:app:assembleRelease`), so libraries aren't also built as packages of their own. In a project without a module `app`, the task runs in every module that has it.

Artifacts are written under `~/.appitool/android/<PackageName>/build/<version>_<build>[_adhoc|_development]/` (falling back to `<yyyy_MM_dd_HH_mm>` when version or build number cannot be resolved) named `<Target>_<flavor_><buildType>.<aab|apk>`. `<PackageName>` is the project's default `applicationId` (flavors share the folder), falling back to `--package-name` / `GOOGLE_PACKAGE_NAME`, then the app name.

### Signing Resolution Order

`build android` resolves signing credentials in the following order:
1. Base64 keystore via `--keystore-base64` / `ANDROID_KEYSTORE` (decoded temporarily into `~/.appitool/android/keystores/<packageName>.keystore` and removed automatically after build).
2. Local keystore file via `--keystore-path` / `ANDROID_KEYSTORE_PATH`.
3. Match Git repository if `--match` is passed (or if `MATCH_GIT_URL` and `MATCH_PASSWORD` are set when no local keystore path was provided). If the Match lookup is attempted and fails — or `--match` is passed without Match storage configured — the build stops with an error instead of producing an unsigned artifact.

### Options

| Option / Flag | Default / `.env` Fallback | Description |
|:---|:---|:---|
| `-d, --distribution <method>` | `appstore` | Distribution method: `adhoc`, `development`, or `appstore`. |
| `--package-name <name>` | `GOOGLE_PACKAGE_NAME` or Gradle-resolved | Target Android package name. |
| `--flavor <name>` | `ANDROID_FLAVOR` | Gradle product flavor (e.g., `production`, `staging`). |
| `-c, --configuration <type>` | `ANDROID_CONFIGURATION` or `Release` | Build configuration/type (`Release`, `Debug`). |
| `--format <format>` | `aab` for `appstore`; `apk` for `adhoc`/`development` | Packaging format (`aab` or `apk`). |
| `--clean` | `false` | Run Gradle `clean` before building. |
| `--silent` / `--no-silent` | `true` (`--silent`) | Suppress (`--silent`) or stream (`--no-silent`) Gradle stdout logs. |
| `--project-dir <path>` | `ANDROID_PROJECT_DIR`, `./android`, or `.` | Android root directory containing `gradlew`. |
| `--keystore-path <path>` | `ANDROID_KEYSTORE_PATH` | Path to local keystore file. |
| `--keystore-base64 <str>` | `ANDROID_KEYSTORE` | Base64-encoded keystore content. |
| `--keystore-password <pass>` | `ANDROID_KEYSTORE_PASSWORD` | Keystore store password. |
| `--key-alias <alias>` | `ANDROID_KEY_ALIAS` | Key alias inside keystore. |
| `--key-password <pass>` | `ANDROID_KEY_PASSWORD` | Key password. |
| `--gradle-opts <opts>` | — | Custom JVM options passed via `GRADLE_OPTS` (automatically appends `-Dorg.gradle.daemon=false` if omitted). |
| `--max-workers <n>` | `ANDROID_MAX_WORKERS`, else Gradle's default (CPU cores) | Maximum parallel Gradle workers, passed as Gradle `--max-workers`. Lower it (e.g. `2`) when a small CI runner runs out of memory; overrides `org.gradle.workers.max`. Must be at least `1`. |
| `--prebuilds` | `false` | Use the React Native libraries that [`prebuilds build`](/commands/prebuilds#appitool-prebuilds-build) compiled. Missing ones come from [rnrepo's server](/commands/prebuilds#using-the-libraries) if it has them, and are compiled with the app if not. Prepare them with the same `-c` (and `--flavor` on Android). |
| `--match` | `false` | Fetch signing keystore from Match Git repository. |

Plus [`MatchStorageOptions`](/commands/overview#matchstorageoptions).

### Examples

```bash
# Build signed release AAB for Google Play using Match keystore
appitool build android -d appstore --match

# Build staging flavor APK cleanly with custom JVM heap
appitool build android -d adhoc --flavor staging --format apk --clean --gradle-opts "-Xmx4g"

# Limit Gradle to 2 parallel workers on a small CI runner
appitool build android -d appstore --match --max-workers 2

# React Native: compile the libraries once, then reuse them
appitool prebuilds build
appitool build android -d adhoc --prebuilds
```
