# `appitool prebuilds`

Compiles the native libraries of a React Native app once and reuses them in later builds. Each library gets a fingerprint of everything it is compiled from. As long as the fingerprint stays the same, the library isn't compiled again.

```bash
appitool prebuilds build               # compiles what is missing
appitool build android --prebuilds     # uses it
appitool build ios --prebuilds
appitool flow ios --prebuilds          # also when releasing
```

### How much time it saves

Clean release builds of a React Native app on a Mac with 10 cores, while other programs were running:

| Build | From source | With `--prebuilds` | Compiling the libraries once |
|:---|:---|:---|:---|
| Android (AAB, two processor types, 4 Gradle workers) | 529–666 s (2 runs) | 216–266 s (3 runs) | 542 s |
| iOS (device archive, Xcode 27.2) | 294–381 s (7 runs) | 187–279 s (3 runs) | 717 s |

- **Libraries:** 31 of 37 were prebuilt on Android, 31 of 36 on iOS. The others, e.g. Firebase, are compiled with the app each time.
- **Android** builds had an empty Gradle build cache.
- **iOS** times with `--prebuilds` include the clone and its `pod install`. Those from source don't include a `pod install`. The libraries are compiled for devices and simulators, which is why compiling them takes longer than one app build.
- **Repeated iOS archives** gain as much: Xcode compiled everything again in the second archive too, with and without `--prebuilds`. Adding `--compilation-cache` made no clear difference for this app (202–228 s, 3 runs).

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

`--prebuilds` of `build` and `flow` uses the files that exist and never compiles extra ones: what is missing or damaged is compiled with the app, as without the option.

- **Setup:** the project needs [`@rnrepo/build-tools`](https://www.npmjs.com/package/@rnrepo/build-tools) with its setup for the platform, because its Gradle and CocoaPods plugins put the files in place. Without it, `--prebuilds` says so and everything is compiled.
- **Only your files:** libraries from rnrepo's own server aren't used in such a build. For that, the others are added to the `denyList` in `rnrepo.config.json` (or taken from its `allowList`) while Gradle runs, and the file is restored afterwards, also after an error or Ctrl-C. On iOS, only the clone's file changes.
- **Space:** each new version of a library adds a file. `appitool clean --prebuilds --unused-for 30` removes old ones.

### iOS app builds

The app is built in a temporary clone of the project, with a `pod install` of its own. So your project keeps its normal pods, and you can go on working in Xcode.

- On a Mac's own disk (APFS), the clone takes no space for unchanged files. On other disks it is a full copy.
- The archive, IPA and derived data are in `~/.appitool/ios/<BundleId>/`, as always. The clone is deleted at the end, so paths of source files in the dSYM don't exist any more. File names and line numbers in crash reports still work.
- `pod install` runs with the environment of the command. If your Podfile reads a variable, e.g. `USE_FRAMEWORKS`, set it as you do for a normal `pod install`. It runs through Bundler when the project's gems are installed.
- In a workspace (monorepo), the folder that holds `node_modules` is cloned. Libraries linked from outside of it stop `prebuilds build`.
- Two builds of the same app can't use `--prebuilds` at the same time: the second one compiles everything.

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
- **Pods:** keep the normal `pod install`. When no prebuilt file can be used, the app is built from the project itself.
- **Trust:** whoever can write to that cache can change what goes into the app. The checksum beside each file finds damage, not a deliberate change. For the strictest releases, leave out `--prebuilds`, or don't cache the folder.

### Requirements

- The packages must be installed (`node_modules`), with Bun, npm, Yarn (`node-modules` linker), or pnpm. The installed files are read, not the lock file.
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
