# `appitool fonts`

Shows the names stored inside font files: the family and style an app refers to, the full name, the PostScript name iOS registers the font under, and the `fontFamily` to use in React Native. It also says when a font is one Apple designs, such as SF Pro or New York, which the App Store refuses to see bundled in an app (ITMS-91182), and, with Apple's system fonts list, whether iOS, macOS and tvOS already offer each font. The names are read from the file itself, without any system font API, so the output is the same on macOS and Linux and is right even when the file name is not.

## Synopsis

```bash
appitool fonts [-f <file|folder> ...] [--code-rules <dir|url>] [--json]
```

Each `-f` names a font file or a folder, and can be repeated. A folder is searched for `.ttf`, `.otf`, `.ttc` and `.otc` files, skipping `.git`, `node_modules`, `Pods`, `build`, `.build`, `DerivedData` and `Carthage` unless you name such a folder yourself. Without `-f`, the current directory is searched.

## Options & Flags

| Option / Flag | Default | Description |
|:---|:---|:---|
| `-f, --file <file\|folder>` | Current directory | Font file or folder to read; repeatable. |
| `--code-rules <dir\|url>` | `APPITOOL_COMPLIANCE_CODE_RULES` | Code rules folder holding `apple-fonts.yaml`, Apple's system fonts list, or a git URL to clone it from, as for [`compliance check`](/commands/compliance#rulebook). Adds each font's iOS, macOS and tvOS availability. A folder named with the flag must hold the file; one from the environment variable without it is ignored. |
| `--json` | `false` | Print one object per file (`path`, `format`, `problem`, `faces[]`), each face with `family`, `style`, `legacyFamily`, `fullName`, `postScriptName`, `vendorID`, `copyright`, `appleFont`, `reactNativeFontFamily` and, with the list, `applePlatforms` (platform to `system`, `downloadable` or `document`; empty when the list does not name the font). |

## What it prints

For each font in a file (a collection, `.ttc` or `.otc`, holds several):

- **Family** and **Style**: the typographic family and subfamily (name ids 16 and 17), else the family and subfamily (1 and 2).
- **Legacy family**: the family older software groups the font under (name id 1), shown only when it differs, as for `Inter Display Medium` in the `Inter Display` family.
- **Full name** (name id 4) and **PostScript name** (name id 6).
- **React Native fontFamily**: the PostScript name. iOS finds a font by it, and picks that exact weight and style. Android looks a font up by its file name in `android/app/src/main/assets/fonts`, so when the file name differs from the PostScript name, appitool suggests renaming the file; the same `fontFamily` then works on both platforms.
- **Apple platforms**, with `apple-fonts.yaml`: for iOS, macOS and tvOS, whether the OS installs the font (`system`, so an app can use it by name without bundling it), downloads it when an app asks (`downloadable`), keeps it only so documents open (`document`), or does not offer it. A font the list does not name says so; SF Pro, SF Compact, SF Mono and New York are not on it, as they are the system UI fonts.
- A warning when the font is one Apple designs, found by the same markers [`compliance check`](/commands/compliance) uses (`apple-font-bundled`): Apple's `OS/2` vendor id, Apple Inc. as copyright holder, trademark owner or manufacturer, or a PostScript name starting with a dot ([TN3214](https://developer.apple.com/documentation/technotes/tn3214-validating-the-fonts-you-ship-in-your-app)).

appitool only reads font files. It never downloads, replaces or removes a font: what to do with a flagged font is up to you.

## Apple's system fonts list

`apple-fonts.yaml` is a snapshot of [Apple's system fonts page](https://developer.apple.com/fonts/system-fonts/), which lists every font Apple's platforms offer and how. The page has no API, so a script in the repository (`scripts/update-apple-fonts.mjs`, Node.js built-ins only) reads it and writes the file:

```bash
# Writes examples/compliance/code-rules/apple-fonts.yaml
mise run apple-fonts

# Into your own code rules folder, or from a copy of the page you saved
node scripts/update-apple-fonts.mjs --out path/to/code-rules/apple-fonts.yaml
node scripts/update-apple-fonts.mjs --from system-fonts.html
```

Each entry is a font's full name and the platforms that offer it; a platform that does not offer the font is left out:

```yaml
source: https://developer.apple.com/fonts/system-fonts/
fetched: "2026-12-15"
fonts:
  - { name: "Chalkboard", iOS: downloadable, macOS: system }
  - { name: "Helvetica Neue", iOS: system, macOS: system, tvOS: system, watchOS: system }
```

A face matches an entry by its full name, else its family and style, else its family alone for a Regular style; case does not matter. The script stops without writing when it finds far fewer fonts than the page lists, which means the page's layout changed. In this repository, a weekly GitHub Actions workflow (`.github/workflows/apple-fonts.yml`, also runnable by hand) runs the script and opens or updates a pull request when the list changed; a new `fetched` date alone is not a change.

A file that is not a TrueType or OpenType font says so: a WOFF or WOFF2 web font, which iOS cannot install, or a file that is not a font at all.

## Examples

```bash
# Every font under the project's assets
appitool fonts -f assets/fonts

# One file, as JSON
appitool fonts -f assets/fonts/Inter-SemiBold.ttf --json

# With iOS, macOS and tvOS availability from Apple's system fonts list
appitool fonts -f assets/fonts --code-rules examples/compliance/code-rules
```

```text
🔤 assets/fonts/Inter-SemiBold.ttf (TrueType)
  Family: Inter   Style: SemiBold
  Legacy family: Inter SemiBold
  Full name: Inter SemiBold
  PostScript name: Inter-SemiBold
  React Native fontFamily: "Inter-SemiBold"
```

```text
🔤 assets/fonts/Chalkboard.ttf (TrueType)
  Family: Chalkboard   Style: Regular
  Full name: Chalkboard
  PostScript name: Chalkboard
  React Native fontFamily: "Chalkboard"
  Apple platforms: iOS downloadable · macOS system · tvOS not offered
  ⚠️  A font Apple designs (OS/2 vendor id APPL). App Store Connect flags bundled copies as ITMS-91182 and refuses such uploads from 2027-10-01 (TN3214).
```
