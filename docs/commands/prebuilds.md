# `appitool prebuilds`

Compiles the native libraries of a React Native app once and reuses them in later builds. Each library gets a fingerprint of everything it is compiled from. As long as the fingerprint stays the same, the library isn't compiled again.

```bash
appitool prebuilds build               # compiles what is missing
appitool build android --prebuilds     # uses it
appitool build ios --prebuilds
appitool flow ios --prebuilds          # also when releasing
```

### How much time it saves

Example: clean release builds of the sample app below. The times of your app depend on its libraries and your computer.

| Build | From source | With `--prebuilds` | Compiling the libraries once |
|:---|:---|:---|:---|
| Android (AAB, two processor types, 4 Gradle workers) | 529–666 s (2 runs) | 216–266 s (3 runs) | 542 s |
| iOS (device archive, Xcode 27.2) | 294–381 s (7 runs) | 187–279 s (3 runs) | 717 s |

- **Libraries:** 31 of 37 were prebuilt on Android, 31 of 36 on iOS. The others, e.g. Firebase, are compiled with the app each time.
- **Android** builds had an empty Gradle build cache.
- **iOS** times with `--prebuilds` include the clone and its `pod install`. Those from source don't include a `pod install`. The libraries are compiled for devices and simulators, which is why compiling them once takes longer than building the app from source.
- **Repeated iOS archives** gain as much: Xcode compiled everything again in the second archive too, with and without `--prebuilds`. Adding `--compilation-cache` to `--prebuilds` made no clear difference (202–228 s, 3 runs).

#### Sample app

| Part | Checked with |
|:---|:---|
| App | A React Native app for Android and iOS with 37 native libraries |
| React Native | 0.88.1 with React 19.3.0, New Architecture and Hermes |
| Android | Gradle 9.5.0, Android Gradle plugin 9.3.1 |
| iOS | Xcode 27.2, CocoaPods 1.16.2 |
| Computer | Mac with 10 cores, other programs were running |
| Date | December 2026 |

::: details Native libraries of the sample app
"Prebuilt" is compiled once and reused. "With the app" is compiled in every app build, for the reason given.

| Library | Version | Android | iOS |
|:---|:---|:---|:---|
| `@dr.pogodin/react-native-fs` | 2.41.0 | Prebuilt | Prebuilt |
| `@invertase/react-native-apple-authentication` | 2.5.1 | Prebuilt | Prebuilt |
| `react-native-bootsplash` | 7.4.0 | Prebuilt | Prebuilt |
| `@react-native-community/netinfo` | 12.0.1 | Prebuilt | Prebuilt |
| `react-native-device-info` | 15.0.2 | Prebuilt | Prebuilt |
| `react-native-enriched-markdown` | 1.2.0 | Prebuilt | Prebuilt |
| `@react-native-firebase/app` | 26.4.2 | With the app: Firebase sets the versions of its parts in the app | With the app: Firebase comes through Swift Package Manager |
| `@react-native-firebase/auth` | 26.4.2 | With the app: Firebase sets the versions of its parts in the app | With the app: Firebase comes through Swift Package Manager |
| `@react-native-firebase/firestore` | 26.4.2 | With the app: Firebase sets the versions of its parts in the app | With the app: Firebase comes through Swift Package Manager |
| `@react-native-firebase/messaging` | 26.4.2 | With the app: Firebase sets the versions of its parts in the app | With the app: Firebase comes through Swift Package Manager |
| `react-native-gesture-handler` | 3.5.1 | Prebuilt | Prebuilt |
| `react-native-get-random-values` | 2.1.0 | Prebuilt | Prebuilt |
| `react-native-google-mobile-ads` | 17.4.0 | With the app: its package contains the app's ad ID | Prebuilt |
| `react-native-keyboard-controller` | 1.24.0 | Prebuilt | Prebuilt |
| `react-native-keychain` | 11.0.0 | Prebuilt | Prebuilt |
| `react-native-linear-gradient` | 2.8.3 | Prebuilt | Prebuilt |
| `react-native-localize` | 3.8.0 | Prebuilt | Prebuilt |
| `@react-native-masked-view/masked-view` | 0.3.2 | Prebuilt | Prebuilt |
| `react-native-mmkv` | 4.3.2 | Prebuilt | Prebuilt |
| `react-native-nitro-fetch` | 1.11.0 | Prebuilt | Prebuilt |
| `react-native-nitro-google-signin` | 2.3.1 | Prebuilt | With the app: parts of it come through Swift Package Manager |
| `react-native-nitro-modules` | 0.37.2 | Prebuilt | Prebuilt |
| `react-native-nitro-text-decoder` | 0.1.2 | Prebuilt | Prebuilt |
| `react-native-nitro-websockets` | 1.5.0 | Prebuilt | Prebuilt |
| `react-native-notify-kit` | 10.11.0 | With the app: its Gradle file needs the app before it | Prebuilt |
| `react-native-permissions` | 5.7.0 | Prebuilt | Prebuilt |
| `react-native-purchases` | 11.1.1 | Prebuilt | Prebuilt |
| `react-native-reanimated` | 4.8.0 | Prebuilt | Prebuilt |
| `react-native-safe-area-context` | 5.11.1 | Prebuilt | Prebuilt |
| `react-native-screens` | 4.31.0 | Prebuilt | Prebuilt |
| `react-native-share` | 12.3.1 | Prebuilt | Prebuilt |
| `react-native-skia` | 3.13.1 | Prebuilt | Prebuilt |
| `react-native-svg` | 15.16.2 | Prebuilt | Prebuilt |
| `react-native-video` | 6.20.0 | Prebuilt | Prebuilt |
| `react-native-worklets` | 0.14.1 | Prebuilt | Prebuilt |
| `react-native-zip-archive` | 9.5.3 | Prebuilt | Prebuilt |
| `@zoontek/react-native-navigation-bar` | 2.0.2 | Prebuilt | Not used |
:::

## `appitool prebuilds check`

Lists the native libraries by platform: reused, to compile, or compiled with the app, with a reason for the last two. It writes no files and doesn't start Gradle.

```bash
appitool prebuilds check [options]
```

| Option / Flag | Default | Description |
|:---|:---|:---|
| `-p, --platform <platform>` | both | `ios` or `android`. `ios` needs macOS with Xcode; without `-p`, iOS is skipped on Linux. |
| `-c, --configuration <name>` | `XCODE_CONFIGURATION` (iOS) and `ANDROID_CONFIGURATION` (Android), else `Release` | Build configuration of the app, e.g. `Release` or `Debug`: see [Configurations and flavors](#configurations-and-flavors). |
| `--flavor <flavor>` | `ANDROID_FLAVOR` | Gradle product flavor of the app. Android only; with `-p ios` it is an error. |
| `--exclude <names>` | — | Comma-separated package names to compile with the app, e.g. a library that causes trouble. An unknown name is an error. |
| `--project-dir <path>` | Current directory | Path to the project root directory (the one with `package.json`). |
| `--fail-on-missing` | `false` | Exit with code `1` when a library has to be compiled. Libraries compiled with the app don't count. |
| `--json` | `false` | Print JSON: one object per platform with `platform`, `configuration`, `flavor` (when there is one) and `libraries[]` (`name`, `version`, `status`: `reused`, `missing`, or `app`, and, where they apply, `file` and `reason`). Messages go to standard error. |

```bash
# Both platforms
appitool prebuilds check

# For a debug build of the app
appitool prebuilds check -c Debug

# Android only, as JSON
appitool prebuilds check -p android --json

# Compile one library with the app
appitool prebuilds check --exclude react-native-svg
```

## `appitool prebuilds build`

Compiles the missing libraries and stores each one in `~/.appitool/<platform>/prebuilds/`. All projects share that folder: the same fingerprint gives the same file.

- **Android:** Gradle compiles them in your project, as a normal build would, and writes only to its usual build folders.
- **iOS:** Xcode compiles them for devices and simulators (arm64) in a temporary clone of the project, because they need pods installed in another way. Your project and its `Pods` stay as they are. The clone leaves out `.git` and `.env` files, and is deleted at the end, also after an error or Ctrl-C.

```bash
appitool prebuilds build [options]
```

| Option / Flag | Default | Description |
|:---|:---|:---|
| `-p, --platform <platform>` | both | `ios` or `android`. `ios` needs macOS with Xcode; without `-p`, iOS is skipped on Linux. |
| `-c, --configuration <name>` | `XCODE_CONFIGURATION` (iOS) and `ANDROID_CONFIGURATION` (Android), else `Release` | Build configuration of the app, e.g. `Release` or `Debug`: see [Configurations and flavors](#configurations-and-flavors). |
| `--flavor <flavor>` | `ANDROID_FLAVOR` | Gradle product flavor of the app. Android only; with `-p ios` it is an error. |
| `--exclude <names>` | — | Comma-separated package names to compile with the app. Libraries that need one of them get another fingerprint, so an app build with `--prebuilds` won't find those. To leave a library out for good, put it on the `denyList` of `rnrepo.config.json`: every command reads that. |
| `--project-dir <path>` | Current directory | Path to the project root directory (the one with `package.json`). |
| `--max-workers <n>` | `ANDROID_MAX_WORKERS`, else Gradle's default | Maximum parallel Gradle workers (Android). |
| `--silent` / `--no-silent` | `true` (`--silent`) | Suppress or stream the output of Gradle and Xcode. |
| `--dry-run` | `false` | Show what would be compiled. |

- When a library fails, the others are finished and stored, and the command ends with code `1`. App builds still work: they compile it with the app.
- Files that change while it compiles aren't stored, because nobody could tell what they were compiled from.

## Configurations and flavors

The libraries must match the build of the app, so both take the same options with the same defaults:

| App build | Matching libraries |
|:---|:---|
| `build ios --prebuilds` | `prebuilds build -p ios` |
| `build ios -c Debug --prebuilds` | `prebuilds build -p ios -c Debug` |
| `build ios -s Staging -c Release-Staging --prebuilds` | `prebuilds build -p ios -c Release-Staging` |
| `build android --flavor staging --prebuilds` | `prebuilds build -p android --flavor staging` |
| `build android -c Debug --flavor staging --prebuilds` | `prebuilds build -p android -c Debug --flavor staging` |

- **Configurations:** each one has files of its own, also when two have the same settings, because a Podfile or Gradle file can treat them differently. So debug and release libraries are never mixed up. `-c` accepts every configuration of the Xcode project and every build type in `android/app/build.gradle`.
- **Both platforms:** without `-p`, both need a configuration of that name. For one that only Xcode has, add `-p ios`.
- **Schemes** (`-s` of `build ios`) don't change how libraries are compiled, so there is no option for them here.
- **Flavors:** most libraries have none, and all flavors share one file of them. A library with flavors gets a file for each, compiled in the variant the app would take. Name several dimensions together, as in Gradle's tasks: `--flavor stagingPlay`.
- **`flow`** builds the same configurations, except that `flow android` always takes `Release`, or `Debug` with `-d development`: see [the table there](/commands/flow#prebuilt-libraries-prebuilds).
- An unknown configuration or flavor stops the command before anything is compiled.

## Using the libraries

`--prebuilds` of `build` and `flow` looks for each library in this order:

1. **Your folder:** the files that `prebuilds build` compiled.
2. **rnrepo's server:** files that [rnrepo](https://rnrepo.org) compiled and published, if it has the library for your versions.
3. **Source:** everything else is compiled with the app.

::: warning Check what comes from rnrepo's server
rnrepo finds a library by its name, its version and the version of React Native (and of `react-native-worklets`, for libraries that need it). It doesn't compare anything else. So a file can be compiled against another version of a dependency than the one your app has, or with other build settings. Such a mismatch can show up as a build error, or only as a crash in the running app.

You are responsible for what your app takes from there:

- Read the `From rnrepo` line in the output of each build. It names these libraries.
- Test the app before you release it.
- Put a library that must not come from there on the `denyList` in [`rnrepo.config.json`](#libraries-from-rnrepo-s-server), or compile it yourself with `prebuilds build`.
:::

- **Setup:** the project needs [`@rnrepo/build-tools`](https://www.npmjs.com/package/@rnrepo/build-tools) with its setup for the platform, because its Gradle and CocoaPods plugins put the files in place. Without it, `--prebuilds` says so and the app is built as without the option.
- **Your settings stay:** while Gradle runs, appitool adds the libraries that must be compiled from source to the `denyList` in `rnrepo.config.json` (or takes them from its `allowList`). The file is restored afterwards, also after an error or Ctrl-C. On iOS, only the clone's file changes.
- **Space:** each new version of a library adds a file. `appitool clean --prebuilds --unused-for 30` removes old ones.

### Libraries from rnrepo's server

`rnrepo.config.json` in the project's root decides which libraries may be prebuilt:

```json
{
  "denyList": {
    "android": ["react-native-reanimated"],
    "ios": ["react-native-reanimated"]
  }
}
```

- **`denyList`:** these libraries are always compiled from source. With an `allowList` instead, only the libraries on it can be prebuilt. Both apply to your folder too, so a library on the `denyList` isn't compiled by `prebuilds build` either.
- **Only your own files for one library:** compile it with `prebuilds build`. Your folder comes first, but when the file is missing there (e.g. after an update), the server is asked again.
- **Patched libraries** never come from the server, because its files don't have your patch. This also covers libraries that are compiled with a patched one. appitool finds patches in `patches/` and `.yarn/patches`, in `patchedDependencies`, and as `patch:` versions in `package.json`.
- **Not detected:** files edited by hand in `node_modules`, patches of React Native itself, and a fork or Git version of a library that has the same version number as the original. Put the affected libraries on the `denyList`.
- **iOS needs both:** a library is only used when the server has it for Debug and for Release. This is a rule of rnrepo.
- **No files yet:** the server often has nothing for a new version of React Native. Then only your folder and the source are used.
- **With `--attest`,** the provenance lists each file from the server with its SHA-256 and address.
- [Libraries compiled with the app](#libraries-compiled-with-the-app) never come from the server in a build with `--prebuilds`.

### iOS app builds

The app is built in a temporary clone of the project, with a `pod install` of its own. So your project keeps its normal pods, and you can go on working in Xcode.

- On a Mac's own disk (APFS), the clone takes no space for unchanged files. On other disks it is a full copy.
- The archive, IPA and derived data are in `~/.appitool/ios/<BundleId>/`, as always. The clone is deleted at the end, so paths of source files in the dSYM don't exist any more. File names and line numbers in crash reports still work.
- `pod install` runs with the environment of the command. If your Podfile reads a variable, e.g. `USE_FRAMEWORKS`, set it as you do for a normal `pod install`. It runs through Bundler when the project's gems are installed.
- In a workspace (monorepo), the folder that holds `node_modules` is cloned. Libraries linked from outside of it stop `prebuilds build`.
- Two builds of the same app can't use `--prebuilds` at the same time: the second one is built as without the option.

### GitHub Actions

Keep the folder in the cache of GitHub Actions. This example releases the iOS app; for Android, use `android` in all places.

```yaml
steps:
  - uses: actions/checkout@v7
  # Install appitool, the packages (node_modules) and the pods here, as for a release without prebuilds.

  - name: Name the libraries this commit needs
    id: libraries
    run: |
      appitool prebuilds check -p ios --json > libraries.json
      echo "key=$(jq -r '.[].libraries[].file // empty' libraries.json | sort | shasum -a 256 | cut -c1-16)" >> "$GITHUB_OUTPUT"
      rm libraries.json

  - uses: actions/cache@v6
    with:
      path: ~/.appitool/ios/prebuilds
      key: prebuilds-ios-${{ steps.libraries.outputs.key }}
      restore-keys: prebuilds-ios-

  - run: appitool prebuilds build -p ios
  - run: appitool flow ios --prebuilds
  - run: appitool clean -p ios --prebuilds --unused-for 30
```

- **Key:** it is made from the file names, which contain the fingerprints. So the cache is saved again only when a library changes. `restore-keys` then brings the newest older cache, and only the changed libraries are compiled.
- **Options:** give `check`, `build` and `flow` the same configuration and flavor.
- **Last step:** it removes libraries that weren't used for 30 days, so the cache doesn't grow. It also deletes the builds, so upload the IPA as an artifact before it if you need it.
- **Pods:** keep the normal `pod install`. `check` and `build` read `ios/Podfile.lock`, and the app build starts from the project's pods.
- **Trust:** whoever can write to that cache can change what goes into the app. The checksum beside each file finds damage, not a deliberate change. For the strictest releases, leave out `--prebuilds`, or don't cache the folder. Files from rnrepo's server are also only as safe as that server.

### Requirements

- The packages must be installed (`node_modules`), with Bun, npm, Yarn (`node-modules` linker), or pnpm.
- appitool reads the library files in `node_modules`, not the package manager's lock file (`bun.lock`, `package-lock.json`, `yarn.lock`, `pnpm-lock.yaml`). A lock file only says which version should be installed. The files also show patches and manual edits, so a changed library is compiled again even when its version stays the same.
- `node` finds the libraries through React Native's own `config` command, the same way autolinking does.
- iOS also needs `ios/Podfile.lock`, so run `pod install` once.
- Compiling needs free disk space for a while: about 8 GB for 31 iOS libraries.

## What changes a fingerprint

| Input | Libraries with a new fingerprint |
|:---|:---|
| Version of a library, its files, or a patch of them | That library, and those compiled with it, also indirectly |
| A pod from a CocoaPods server that a library needs | The libraries that need it (iOS) |
| Xcode or its Swift compiler, `ios/Podfile`, the build settings of the configuration in the Xcode project | All (iOS) |
| Java, Gradle files and properties outside the app's module, React Native and `android.` settings in `~/.gradle/gradle.properties` | All (Android) |
| The configuration (`-c`) | All: each configuration has files of its own |
| The flavor (`--flavor`), and lines such as `missingDimensionStrategy` in the app's Gradle file | Libraries that have flavors, and those compiled with them (Android) |
| Version of React Native, patches of its packages, fields of `package.json` a library's build can read | All |

These change nothing: the app's own code, its version, build number, bundle ID and signing, JavaScript-only packages, unrelated libraries, the location of the project, and files that builds write into `node_modules`. When it's unclear whether something matters, it counts: compiling once too often costs minutes, a wrong reuse costs much more.

## Libraries compiled with the app

Some libraries can't be prebuilt. The output names the reason:

- `@react-native-firebase/*`, `react-native-google-mobile-ads` (Android), `react-native-notify-kit` (Android), `expo` (Android), and `react-native-nitro-google-signin` (iOS).
- Libraries whose Gradle files or podspec read the app's `app.json`: the settings of one app could end up in another.
- Libraries without code for iOS, e.g. `react-native-navigation-mode`, which only has a header file there (iOS).
- Packages the app uses several pods of, e.g. `react-native-notify-kit` with a notification service extension (iOS): rnrepo would put one file in place of all of them.
- `expo-modules-core` in debug apps (Android): rnrepo always leaves it to them.
- Libraries with flavors of their own, when no `--flavor` is given (Android).
- Libraries on the `denyList` of `rnrepo.config.json`, or not on its `allowList`, and those named with `--exclude`.
