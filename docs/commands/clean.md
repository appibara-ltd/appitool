# `appitool clean`

Scans `~/.appitool/ios` and `~/.appitool/android` and deletes previously built archives (`.xcarchive`, `.ipa`, `.aab`, `.apk`), optional Xcode DerivedData directories, (with `--source-packages`) Swift package checkouts, (with `--assets`) downloaded store assets under `~/.appitool/assets` (plus the legacy `~/.appitool/screenshots` folder used by older versions), and (with `--prebuilds`) prebuilt native libraries. System folders such as `~/.appitool/android/keystores` and `tmp` are preserved, and asset folders are only touched with `--assets`.

## Synopsis

```bash
appitool clean [options]
```

## Options & Flags

| Option / Flag | Default | Description |
|:---|:---|:---|
| `-p, --platform <platform>` | `all` | Platform to clean: `ios`, `android`, or `all`. |
| `--dd, --derived-data` | `false` | Also clean Xcode `derivedData` directories under `~/.appitool/ios/<project>/derivedData`, and the `compilationCache` beside them (see [`build ios --compilation-cache`](/commands/build#compilation-cache)). Swift package checkouts in `~/.appitool/ios/<project>/SourcePackages` are kept (see `--source-packages`). |
| `--ddo, --derived-data-only` | `false` | Only clean Xcode `derivedData` and `compilationCache` directories without deleting build archives. |
| `--sp, --source-packages` | `false` | Also clean Swift Package Manager checkouts under `~/.appitool/ios/<project>/SourcePackages` (`-clonedSourcePackagesDirPath`), and `SourcePackages-prebuilds` beside it. They are fetched again on the next build; use it to recover from a broken package state. Ignored with `-p android`. Combined with `--ddo`, cleans derived data and packages but no build archives. |
| `--assets` | `false` | Also clean downloaded store assets (screenshots, header/search images, Google Play graphics, their sync manifests, and downloaded `metadata/` text files) under `~/.appitool/assets/<project>/<store>/` and the legacy `~/.appitool/screenshots/<project>/<store>/` (removed once empty). A custom `STORE_ASSETS_PATH` folder is never cleaned (it usually lives in your project). `-p ios` limits it to `apple` and `apple-product-pages`, `-p android` to `google` and `google-product-pages`, `all` cleans every store folder. Combined with `--ddo`, cleans derived data and assets but no build archives. |
| `--prebuilds` | `false` | Also clean the libraries and Swift packages that [`prebuilds build`](/commands/prebuilds) stored in `~/.appitool/<platform>/prebuilds`. They are compiled again when needed. Without this option they stay, and the output says how much space they take. |
| `--unused-for <days>` | — | With `--prebuilds`: only libraries that no app used for this many days. Compiling a library counts as a use. |
| `-b, --bundle-id <id>` | — | Clean everything of one app only, by its bundle ID or Android package name: builds, derived data, compilation cache, Swift packages, store assets, and prebuilt libraries that no other app uses. `-p` limits it to one platform. Its keystore is kept, because a lost one can't be made again. Can't be combined with `--ddo` or `--unused-for`. |
| `--dry-run` | `false` | Scan and display items with disk sizes without deleting anything. |

## Examples

```bash
# Preview all build artifacts and Xcode DerivedData that would be removed
appitool clean --derived-data --dry-run

# Delete all iOS and Android build artifacts (keeps DerivedData)
appitool clean

# Delete only Xcode DerivedData directories
appitool clean --ddo

# Reset Xcode DerivedData and Swift package checkouts, keeping build archives
appitool clean --ddo --sp

# Clean only Android build outputs
appitool clean -p android

# Preview build artifacts plus downloaded App Store assets for iOS
appitool clean -p ios --assets --dry-run

# Android builds, and prebuilt libraries nobody used for a month
appitool clean -p android --prebuilds --unused-for 30

# Preview everything appitool keeps for one app
appitool clean -b com.example.app --dry-run
```
