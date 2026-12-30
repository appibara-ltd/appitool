# Global User Rules
- Always keep responses concise, brief, and direct. Do not provide detailed background explanations unless explicitly requested by the user.
- NEVER execute terminal commands or code directly, except for read-only Git inspection commands (e.g., `git diff`, `git status`, `git log`). Any mutating, building, or destructive commands must always be presented to the user to execute.
- NEVER make assumptions or hallucinate. Unless explicitly asked for a brainstorming session, all answers must be grounded in verified facts, code evidence, or official documentation references.
- When asked for a commit message, provide ONLY the message formatted inside a markdown code block (never wrapped inside shell commands like `git commit -m`).
- Focus strictly on verified solutions and immediate action.

# OpenAPI Management Rules
- To maintain minimal binary size and fast build times, OpenAPI targets must generate ONLY the endpoints actively used in the codebase.
- Whenever code introduces or calls a new API endpoint, immediately add its exact path to `filter.paths` in the corresponding target's `openapi-generator-config.yaml`.
- Whenever an existing API endpoint is removed or no longer referenced, immediately remove its path from `filter.paths` in the corresponding target's `openapi-generator-config.yaml`.
- `Sources/AppStoreConnectAPI/openapi.json` is Apple's spec (currently 4.6.1) with local patches that must be re-applied whenever the spec is replaced:
  - `BundleIdPlatform` enum includes `SERVICES` (returned by the API for Services IDs).
  - `fields[appKeywords]` query parameters have no empty `"enum": []` (the generator emits uncompilable empty enums).
  - `AppAssetLibraryPlacement.relationships` is `allOf` [image, video] relationships instead of a `oneOf` discriminated by `mediaType` (that property only exists in `attributes`, so decoding would fail).
  - `AppAssetLibraryPlacementCreateRequest.data.anyOf` and `AppAssetLibraryPlacementOrderingRequestCreateRequest.data.anyOf` are renamed to `x-appitool-removed-anyOf` (validation-only constraints that generate empty wrapper payloads).
- `ScreenshotDisplayType` is generated through `filter.schemas` (no generated path references it since screenshots moved to the Asset Library); `AppleScreenshotSlot` maps each display type to its verified placement group.
  - `AppAssetLibraryPlacementState` and `AppAssetLibraryAssetState` have their `enum` renamed to `x-appitool-known-values` (plain strings; the live API returns undocumented values such as `ACTIVE`).
  - `AppAssetLibraryImage.attributes` is `$ref` `AppAssetLibraryImageAwaitingUploadAttributes` (common attributes + `uploadOperations`, a superset of every state variant) instead of a `oneOf` discriminated by `state`, so unknown states still decode.
- `Sources/GooglePlayStoreAPI/openapi.json` has one local addition that must be re-applied whenever the spec is replaced: the path `/androidpublisher/v3/applications/{packageName}/tracks/{track}/releases` with the schemas `ListReleaseSummariesResponse`, `ReleaseSummary` and `ArtifactSummary`, from Google's discovery document. `releaseLifecycleState` is a plain string, so new states still decode.

# Vendored C Libraries (MarketingRenderer)
- `Sources/CHarfBuzz/` is HarfBuzz (currently 15.2.0), unmodified: upstream `src/` built through `harfbuzz-build.cc`, plus `COPYING`.
- `Sources/CStb/` holds stb_image (currently 2.34) and stb_image_write (currently 1.19) from `nothings/stb`. `stb_image.h` is unmodified; `stb_image_write.h` has one local patch that must be re-applied whenever it is replaced:
  - In the JPEG writer, `subsample = 0;` instead of `subsample = quality <= 90 ? 1 : 0;` (always 4:4:4 chroma). Upstream's 4:2:0 subsampling blurs colored text and edges on solid backgrounds, and the default `--quality 0.9` (level 90) would trigger it. The line carries an `appitool-marketing` comment, and `JPEGEncodingTests` fails if the patch is missing.
- Whenever a vendored library is updated, update its version in this section and in the "Vendored libraries" table of `docs/commands/marketing.md`.

# MarketingRenderer on WebAssembly
- `MarketingRendererWeb` (JavaScriptKit, `wasm32-unknown-wasip1`) exposes MarketingRenderer to JavaScript as `globalThis.appitoolMarketing`. Its JavaScriptKit dependencies are WASI-only and its source is wrapped in `#if os(WASI)`, so the appitool binary never links JavaScriptKit.
- MarketingRenderer must keep building for WASI: no mmap, URLSession or threads there (guard with `#if os(WASI)`; CHarfBuzz defines `HB_NO_MT` on WASI), and `Int` is 32-bit, so never write `Int(UInt32.max)` or unchecked size products (use `UInt32(exactly:)` / `multipliedReportingOverflow`).
- On WASI, MarketingRenderer imports `FoundationEssentials` (+ `WASILibc`) instead of `Foundation`, so ICU stays out of the module (78 MB → ~10 MB with wasm-opt). Use only FoundationEssentials APIs, or the WASI shims in `Geometry.swift` (CGRect/CGPoint/CGSize with Linux Foundation semantics) and `WASISupport.swift` (`trimmingCharacters`, `localizedDescription`, `NSLock`). No `String(format:)`, `NSString`, `JSONSerialization` or `padding(toLength:)` outside `#if !os(WASI)`.
- The renderer is compiled for speed, not size: `rendererSwiftSettings` (`-O`, in debug builds too, or the tests take minutes) in `Package.swift`, pixels loaded and stored through `Sources/CPixels` (SIMD, ours, not vendored), and `wasm-opt -O3` in the build script. Shortcuts and caches must not change a byte of the image; `ExactShortcutTests` compares them with the plain path, so give a new one a switch there.
- Releases build it with `scripts/build-marketing-wasm.sh` (requires binaryen's `wasm-opt`), smoke-test it with `scripts/marketing-wasm-smoke.mjs`, and publish `appitool-marketing-wasm.tar.gz`. Keep `WASM_SDK_SHA256` in `release.yml` and `Docker/Dockerfile` in sync with `SWIFT_VERSION`.
- Whenever the JavaScript API changes, update the "WebAssembly" section of `docs/commands/marketing.md`.

# Environment Variables & Configuration Architecture
- Reading environment variables (`ProcessInfo.processInfo.environment`, `getenv`, etc.) is strictly permitted ONLY within `Commands/` (and `Core/` as an exception).
- `Flow/`, `Tasks/`, and `Services/` must NEVER read environment variables directly. They must receive all required configurations, credentials, URLs, and keys purely via function arguments, initializers, or context objects.
- Commands are responsible for resolving CLI options with environment variable fallbacks and passing the resolved values down into Tasks, Services, and Flow.
- Whenever code introduces or reads a new environment variable, immediately add it to `.env.example` with a descriptive comment and placeholder value.
- Whenever an existing environment variable is removed or no longer referenced in the codebase, immediately remove it from `.env.example`.

# CLI Option Standards
- Single-character shorthands form a closed, global set. Each letter means exactly one concept in every command, and ONLY these may exist:
  - `-d, --distribution` · `-p, --platform` · `-b, --bundle-id` · `-t, --type` · `-s, --scheme` · `-c, --configuration`
  - `-l, --limit` · `-o, --output` · `-e, --email` · `-f, --file` · `-r, --roles` · `-m, --message`
  - `-n, --name` · `-g, --google-key` · `-k, --keystore` · `-w, --where`
- Every other option must use `name: .long` only (e.g., `--locale`, `--id`, `--username`, `--udid`, `--uuid`, `--uid`, `--url`, `--e2e`, `--title`, `--from`, `--to`, `--order-by`, `--page-token`, `--app-version`, `--visible-apps`, `--binary`, `--dry-run`, `--package-name`, `--project`, `--project-dir`, `--workspace-path`, `--workspace-name`, `--team-id`, `--release-notes`, `--flavor`, `--format`, `--all`, `--alias`, `--identifiers`, `--anonymous`, `--data`, `--tag-prefix`, `--portal-id`, `--device-ids`).
- Letters `-a`, `-A`, `-i`, `-u`, `-v` must never be used. Adding a new letter to the set above requires explicit user approval.
- Destructive or state-changing flags (`--force`, `--replace`, `--merge`, `--all`) are always long-only.
- Use one canonical name per concept across all commands (e.g., `-b, --bundle-id` for a single bundle identifier, never `--app-identifier`; `--identifiers` for comma-separated bundle identifiers; `--keystore-password`, never `--store-password`; `--wait-processing`, never `--wait`; `--workspace-path` for `.xcworkspace` paths).
- Multi-letter abbreviations are allowed only as double-dash custom longs alongside the full name (e.g., `[.customLong("dd"), .long]` → `--dd, --derived-data`; `--ddo, --derived-data-only`). Never use single-dash multi-letter flags.
- Boolean output-suppression uses `--silent` / `--no-silent` (`inversion: .prefixedNo`) and defaults to `true` (silent) in every command.
- Actions are subcommands, values are options, and values are never positional arguments (e.g., `match ios nuke -t development` and `match ios prune --all`, never `match ios --nuke`, `match ios nuke development`, or `match ios prune all`). Options that only apply to one action belong to that action's subcommand; options shared by sibling actions go in a shared `OptionGroup`.
- Never alias semantically different concepts under the same option (e.g., `--bundle-id` and `--app-id` are distinct concepts and must never be aliases for the same option), and never add extra aliases for the same concept (e.g., no `--workspace-root` alongside `--project-dir`).

# Command Structure Conventions
- Commands partitioned into platform-specific subcommands (e.g., `ios` and `android`) must be grouped into a dedicated subdirectory inside `Sources/appitool/Commands/` named after the root command (e.g., `Commands/Build/` for `BuildCommand.swift`, `BuildIOSCommand.swift`, `BuildAndroidCommand.swift`, and `Commands/Check/` for `CheckCommand.swift`, `CheckIOSCommand.swift`, `CheckAndroidCommand.swift`).
- Standalone commands without platform subcommands remain directly under `Sources/appitool/Commands/`.
- Store commands (`apple`, `google`, `firebase`) use `<store> <resource> <action>`: the resource is a plural noun group command and the action is a single verb (e.g. `apple users list`, `google invitations cancel`, `firebase apps create`), never a dashed action name such as `list-users`. Prefer the verbs `list`, `create`, `update`, `delete`, plus resource-specific verbs (`prune`, `disable`, `invite`, `cancel`, `grant`, `revoke`, `sync`, `export`). The same concept uses the same resource and verb in every store (e.g. `invitations list|cancel`). `CommandStructureTests` enforces this.

# Flow Preset Structure Conventions
- Flow presets are grouped by platform under `Sources/appitool/Flow/Presets/`: `iOS/` (iOS presets + `IOSPresetHelpers.swift`), `Android/` (Android presets + `AndroidPresetHelpers.swift`), and `Shared/` (cross-platform helpers such as `FirebasePresetHelpers.swift`). `FlowPreset.swift` stays at the `Presets/` root.
- Each helper type lives in exactly one file named after the type (no `+Suffix` split files), organized with `// MARK: - <Stage>: <Topic>` sections in pipeline order (Setup → Prebuild → Build → Release).
- Stage logic shared by presets belongs in the platform helper; presets only supply what differs (profile type, remote build-number source, export method/format, release destination). Presets must never call CLI commands; reuse Tasks/Services instead.

# Console Log Icon Standards
- Every icon in a `Log(...)` / `print(...)` string must be a 2-column emoji (Unicode East Asian Width `W`, default emoji presentation) followed by exactly one space (e.g. `"🟢 Done"`, `"  ✅ Uploaded"`), so lines align in every terminal.
- Never use text-presentation emoji that need U+FE0F (`🗑️ ℹ️ 🏷️ ⏭️ ↩️ ⚠️ ✉️ ⚙️ ✍️ 🏗️`): terminals count them as 1 column but draw 2. Use wide equivalents instead (`🚮 💡 🔖 ⏩ 🔙 🟡 📧 🔧 📝 🔨`), and never append U+FE0F to an already wide emoji (`🟡️`).
- Never start a log line with a 1-column symbol (`✔ ✓ ↕ ↻ ◆`); use `✅` for sub-step results. Arrows and bullets inside text (`→`, `◦`) and fixed-width table cells (e.g. a `✓` badge column) are typography, not icons, and may stay narrow.
- Status icons are fixed: `🟢` success, `🟡` warning/notice/dry-run, `🔴` error. Generated Markdown (e.g. `### ⚠️ Breaking Changes` in release notes) is not console output and is exempt.

# Documentation Synchronization Rules (STRICT)
- Documentation under `docs/` MUST NEVER become outdated. Every code change that affects CLI behavior, options, environment variables, architecture, or workflows MUST update the corresponding documentation in the same task before finishing.
- **Commands & Subcommands**: Whenever a command or subcommand is added, renamed, modified, or removed:
  - Immediately create, update, or remove its reference page under `docs/commands/<command>.md`.
  - Immediately update the command table in `docs/commands/overview.md`, the sidebar in `docs/.vitepress/config.mts`, and the page order list in `docs/scripts/generate-llms.mjs`.
- **CLI Options, Flags & OptionGroups**: Whenever any `@Option`, `@Flag`, `@Argument`, default value, alias, or shared `OptionGroup` (`Core/CredentialsOptions.swift`) is added, changed, or removed, immediately update all affected `docs/commands/*.md` pages and `docs/commands/overview.md`.
- **Environment Variables & Local Paths**: Whenever an environment variable or `AppitoolPaths` layout changes, immediately update `docs/guide/configuration.md` alongside `.env.example`.
- **Flow, Presets, Match & Installation**: Whenever `Flow` stages, presets, error handling, `Match` behavior, `install.sh`, or `self-update` changes, immediately update the relevant pages in `docs/guide/` and `docs/index.md`.
- **CLI Version (single source of truth)**: The version lives ONLY in `version:` of `Sources/appitool/appitool.swift`. Docs read it dynamically via `docs/scripts/version.mjs` (VitePress nav badge and `{{ $theme.appitoolVersion }}` in Markdown; use a `-vue` fence suffix such as ` ```text-vue ` inside code blocks). `npm run llms:generate` substitutes it into `llms.txt`/`llms-full.txt` and syncs `docs/package.json`. Never hardcode the current version in docs.
- **AI / LLM Context Synchronization**: Whenever any Markdown page under `docs/` is created, edited, or deleted, immediately update `docs/public/llms.txt` and `docs/public/llms-full.txt` to match (keeping them synchronized directly or instructing the user to run `cd docs && npm run llms:generate`).
- **Accuracy Mandate**: Every documented flag, shorthand, default, environment variable fallback, and behavior in `docs/` must strictly match the actual Swift implementation—never leave speculative or stale documentation.

# Execution & Workflow Guidelines
- Before building or executing commands, always ensure the local repository is up to date by running `git pull`.
- Always run `swift run appitool -h` first to discover existing/new subcommands and options before executing specific commands.
- The CLI can be built and executed directly via Swift Package Manager:
  ```bash
  swift run appitool <subcommand> [options]
  ```
- For minimal release binary size, always build with release configuration and strip debug/global symbols:
  ```bash
  swift build -c release && strip .build/release/appitool
  ```
