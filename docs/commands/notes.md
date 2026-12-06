# `appitool notes`

Generates categorized Markdown release notes from Git commit history between two tags or revisions (`git log --no-merges`).

## How Commits Are Categorized

`GenerateReleaseNotesTask` parses Conventional Commit prefixes (`type(scope)!: description`) into sections, in this order:
- Breaking changes → **`### ⚠️ Breaking Changes`**: any type marked with `!` (e.g. `feat(api)!:`) or whose body has a `BREAKING CHANGE:` (or `BREAKING-CHANGE:`) footer. A breaking commit appears only here, not also in its type's section.
- `feat` → **`### 🚀 Features`**
- `fix` → **`### 🐛 Bug Fixes`**
- `perf` → **`### ⚡ Performance`**
- `docs` → **`### 📝 Documentation`**
- All other commit types / non-conventional commits → **`### 🔧 Other Changes`**

Within each section, scoped commits are grouped under `- **<scope>**:`. When `remote.origin.url` resolves to an HTTP/HTTPS/SSH Git host, each commit gets a link with its short hash (e.g. `([abc1234](https://github.com/org/repo/commit/abc1234))`); otherwise the hash is shown as `(abc1234)`. Hashes have no `#`, which GitHub would read as a pull request or issue number. Files written with `-o` end with a newline.

The same task writes the plain-text store release notes of `flow` presets (no headings, bold or links), with the same sections.

## Synopsis

```bash
appitool notes [options]
```

## Options

| Option | Default | Description |
|:---|:---|:---|
| `--from <ref>` | Latest Git tag at or before `--to` (or last 20 commits if untagged) | Starting Git tag or commit reference (exclusive). |
| `--to <ref>` | `HEAD` | Ending Git tag or commit reference (inclusive). When `--from` is omitted and `--to` is itself a matching tag, the notes start at the **previous** matching tag (`appitool notes --to v1.2.0` gives v1.2.0's changes; if there is no earlier tag, the last 20 commits up to it). Without `--to`, a `HEAD` that already sits on a matching tag gives no commits. |
| `--tag-prefix <prefix>` | — | Filter auto-detected tags by prefix when `--from` is omitted (e.g. `v`, `ios-v`, `android-`). |
| `--compare-link` | Off | Append `**Full Changelog**: <repo>/compare/<from>...<to>` (GitHub-style compare URL). Added only when the range starts at a tag or `--from`, `remote.origin.url` resolves to a web host, and there are notes. `<to>` is `--to`, or `HEAD`'s short hash. |
| `-o, --output <path>` | Print to stdout | File path to write the generated Markdown release notes. |

## Examples

```bash
# Auto-detect commits since the latest Git tag (or last 20 commits if untagged)
appitool notes

# Auto-detect commits since the latest iOS-prefixed tag (e.g. ios-v1.2.0..HEAD)
appitool notes --tag-prefix ios-v

# Print release notes from v0.8.0 to HEAD
appitool notes --from v0.8.0

# Notes of the v0.9.0 release (from the previous v* tag), with a compare link
appitool notes --to v0.9.0 --tag-prefix v --compare-link

# Generate notes between two tags and save to CHANGELOG_DRAFT.md
appitool notes --from v0.8.0 --to v0.9.0 -o CHANGELOG_DRAFT.md
```
