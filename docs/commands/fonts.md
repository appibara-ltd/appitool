# `appitool fonts`

Shows the names stored inside font files: the family and style an app refers to, the full name, the PostScript name iOS registers the font under, and the `fontFamily` to use in React Native. It also says when a font is one Apple designs, such as SF Pro or New York, which the App Store refuses to see bundled in an app (ITMS-91182). The names are read from the file itself, without any system font API, so the output is the same on macOS and Linux and is right even when the file name is not.

## Synopsis

```bash
appitool fonts [-f <file|folder> ...] [--json]
```

Each `-f` names a font file or a folder, and can be repeated. A folder is searched for `.ttf`, `.otf`, `.ttc` and `.otc` files, skipping `.git`, `node_modules`, `Pods`, `build`, `.build`, `DerivedData` and `Carthage` unless you name such a folder yourself. Without `-f`, the current directory is searched.

## Options & Flags

| Option / Flag | Default | Description |
|:---|:---|:---|
| `-f, --file <file\|folder>` | Current directory | Font file or folder to read; repeatable. |
| `--json` | `false` | Print one object per file (`path`, `format`, `problem`, `faces[]`), each face with `family`, `style`, `legacyFamily`, `fullName`, `postScriptName`, `vendorID`, `copyright`, `appleFont` and `reactNativeFontFamily`. |

## What it prints

For each font in a file (a collection, `.ttc` or `.otc`, holds several):

- **Family** and **Style**: the typographic family and subfamily (name ids 16 and 17), else the family and subfamily (1 and 2).
- **Legacy family**: the family older software groups the font under (name id 1), shown only when it differs, as for `Inter Display Medium` in the `Inter Display` family.
- **Full name** (name id 4) and **PostScript name** (name id 6).
- **React Native fontFamily**: the PostScript name. iOS finds a font by it, and picks that exact weight and style. Android looks a font up by its file name in `android/app/src/main/assets/fonts`, so when the file name differs from the PostScript name, appitool suggests renaming the file; the same `fontFamily` then works on both platforms.
- A warning when the font is one Apple designs, found by the same markers [`compliance check`](/commands/compliance) uses (`apple-font-bundled`): Apple's `OS/2` vendor id, Apple Inc. as copyright holder, trademark owner or manufacturer, or a PostScript name starting with a dot. Use the system font instead (`fontFamily: 'System'`, `UIFont.systemFont`, `Font.system`).

A file that is not a TrueType or OpenType font says so: a WOFF or WOFF2 web font, which iOS cannot install, or a file that is not a font at all.

## Examples

```bash
# Every font under the project's assets
appitool fonts -f assets/fonts

# One file, as JSON
appitool fonts -f assets/fonts/Inter-SemiBold.ttf --json
```

```text
🔤 assets/fonts/Inter-SemiBold.ttf (TrueType)
  Family: Inter   Style: SemiBold
  Legacy family: Inter SemiBold
  Full name: Inter SemiBold
  PostScript name: Inter-SemiBold
  React Native fontFamily: "Inter-SemiBold"
```
