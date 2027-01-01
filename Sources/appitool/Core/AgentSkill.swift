import Foundation

/// The appitool agent skill (`SKILL.md`, Agent Skills format) and its installer.
///
/// The skill is written to `<root>/.agents/skills/appitool/SKILL.md`, the location shared by Codex, Cursor, and other
/// agents. Claude Code reads only `.claude/skills/`, so `<root>/.claude/skills/appitool` becomes a relative symlink to
/// that folder. `content` must stay identical to `docs/public/skills/appitool/SKILL.md` (checked by tests).
enum AgentSkill {
    static let name = "appitool"

    /// What happened to `<root>/.claude/skills/appitool` during an install.
    enum ClaudeLinkStatus: Equatable {
        /// The symlink was created.
        case created
        /// The symlink already pointed to the skill.
        case alreadyLinked
        /// Something else already exists there (a folder, a file, or another symlink); it was left unchanged.
        case keptExisting
    }

    /// `<root>/.agents/skills/appitool/`
    static func skillDirectory(root: URL) -> URL {
        root.appendingPathComponent(".agents/skills/\(name)", isDirectory: true)
    }

    /// `<root>/.agents/skills/appitool/SKILL.md`
    static func skillFile(root: URL) -> URL {
        skillDirectory(root: root).appendingPathComponent("SKILL.md")
    }

    /// `<root>/.claude/skills/appitool`
    static func claudeLink(root: URL) -> URL {
        root.appendingPathComponent(".claude/skills/\(name)")
    }

    /// Symlink target relative to `.claude/skills/`, so the link keeps working when the folder is moved or cloned.
    static let claudeLinkDestination = "../../.agents/skills/\(name)"

    /// Writes `SKILL.md` (overwriting an existing one) and links it for Claude Code without replacing anything else
    /// that is already at the Claude Code path.
    @discardableResult
    static func install(root: URL, fileManager: FileManager = .default) throws -> ClaudeLinkStatus {
        try fileManager.createDirectory(at: skillDirectory(root: root), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: skillFile(root: root), options: .atomic)

        let link = claudeLink(root: root)
        // `attributesOfItem` does not follow symlinks, so a broken symlink still counts as existing.
        if let attributes = try? fileManager.attributesOfItem(atPath: link.path) {
            let isOurLink = attributes[.type] as? FileAttributeType == .typeSymbolicLink
                && (try? fileManager.destinationOfSymbolicLink(atPath: link.path)) == claudeLinkDestination
            return isOurLink ? .alreadyLinked : .keptExisting
        }
        try fileManager.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileManager.createSymbolicLink(atPath: link.path, withDestinationPath: claudeLinkDestination)
        return .created
    }

    /// The skill text. Keep it identical to `docs/public/skills/appitool/SKILL.md`.
    static let content = """
    ---
    name: appitool
    description: Use when a task involves the appitool CLI (alias aptl) - building, code signing (match), or releasing (flow) iOS and Android apps, managing App Store Connect, Google Play Console, or Firebase resources such as apps, versions, profiles, certificates, devices, users, screenshots, custom product pages, store metadata, App Distribution, Auth, and Firestore, checking an iOS project or built app against the App Store Review Guidelines before submission (compliance), inspecting a local iOS or Android project, rendering store marketing images (App Store and Google Play screenshots with text), writing release notes from git, sending Slack or KokoNo push notifications, or signing and verifying build provenance.
    ---

    # appitool

    appitool is a Swift CLI for iOS and Android builds, code signing, and releases, and for App Store Connect, Google Play Console, and Firebase. `aptl` is a shorter name for the same binary.

    ## Before running a command

    1. Run `appitool <command> [<subcommand> ...] -h`. The live help matches the installed version; trust it over memory and over these notes. `appitool --version` prints the version.
    2. For details, fetch only the page you need. If the web is not available, the `-h` output is enough.
       - Index of all pages: https://appitool.appibara.com/llms.txt
       - Everything in one plain-text file: https://appitool.appibara.com/llms-full.txt
       - All commands and shared options: https://appitool.appibara.com/commands/overview
       - One command: https://appitool.appibara.com/commands/<command>, where `<command>` is one of flow, build, check (latest store and distribution build info), compliance (App Store review rejection risks: `compliance check` scans a project, a built app or a simulator run, `compliance review` prepares the semantic review), match, apple, google, firebase, inspect (local project metadata), prebuilds (compiles the Swift packages of an iOS app and the native libraries of a React Native app once, to reuse them in later builds), marketing (render store marketing images from a layout and a content JSON, or many from one batch manifest; `appitool marketing schema` lists every JSON key with its type), clean, notes (release notes from git), kokono (KokoNo push notifications: `--e2e` encrypts for one or several phones, plus `--image`, `--markdown` and `--critical`), slack, self-update, attestation (sign any file, verify build provenance, manage signing keys), skills
       - Environment variables and `.env`: https://appitool.appibara.com/guide/configuration

    ## Conventions

    - Store commands are `<store> <resource> <action>`: `appitool apple users list`, `appitool google metadata upload`. There are no dashed actions such as `list-users`. Some groups are nested deeper (`appitool firebase firestore query`), and `match` needs `ios` or `android`, which default to `sync` (`appitool match ios` runs `match ios sync`), or `reencrypt` to change the repository password.
    - Values are always options, never positional: `appitool apple metadata upload -f ./store/apple`, not `appitool apple metadata upload ./store/apple`, and `appitool firebase firestore get --path users/alice`.
    - Single-letter options mean the same thing in every command: `-d` distribution, `-p` platform, `-b` bundle-id, `-t` type, `-s` scheme, `-c` configuration, `-l` limit, `-o` output, `-e` email, `-f` file, `-r` roles, `-m` message, `-n` name, `-g` google-key, `-k` keystore, `-w` where (a Firestore query filter such as `-w 'status == active'`). Every other option is long-only, such as `--locale`, `--app-version`, `--package-name`, and `--dry-run`.
    - Credentials and defaults come from environment variables or a `.env` file in the current directory, for example `APPLE_KEY_ID`, `APPLE_ISSUER_ID`, `APPLE_KEY`, `APPLE_BUNDLE_ID`, `GOOGLE_KEY`, `GOOGLE_PACKAGE_NAME`, and `MATCH_PASSWORD`. The configuration page lists them all.

    ## Store images and custom product pages

    - For more than one image (languages, sizes, slides), write one batch manifest instead of many `marketing render` calls: `appitool marketing template -t batch` prints a starting file, `appitool marketing batch -f marketing.json --dry-run` lists the images. Its output folders are what `apple assets upload` and `google assets upload` read.
    - iPhone and iPad can have their own slides, order, and texts in the same manifest (`"version": 2` with `targets[].slides`); `--target <name>` renders one of them.
    - For another font on single words or a whole text, name it in the manifest's `render.fonts` (or `marketing render --named-font accent=<file>`). Then use `"font": "accent"` on a text span, or `font.name` in the layout. `"scale": 1.5` on a span makes words larger. For characters the main font lacks (Arabic, CJK, emoji), use `fallback_fonts` / `--fallback-font` instead.
    - Read the warnings `marketing` prints (cut text, dropped tags, low contrast, missing characters): the command still succeeds, but the image is probably not what was wanted. Look at the rendered images before uploading them.
    - To set release notes after the upload: `appitool apple builds update --release-notes "…"` (TestFlight, latest build unless `--build-number` is given, `--wait-processing` if it is still processing) and `appitool google releases update --track internal --release-notes "…"` (Google Play). Both take `--notes-locale` and `--dry-run`; `apple builds list` and `google releases list` show what is there.
    - A custom product page is an extra App Store page with its own link, managed with `appitool apple product-pages list|check|create|update|delete|export|import`. `apple assets` and `apple metadata upload` work on it only with `--product-page <id|name>`; without that option they change the app's own App Store version.
    - To make sure a page can be edited, creating it (or its next version) when needed: `appitool apple product-pages check -n "Winter" --status editable || appitool apple product-pages create -n "Winter"`.
    - To make a page's screenshots match a folder: `appitool apple assets upload --product-page "Winter" --replace --prune -f ./store/apple --dry-run`, then the same without `--dry-run`. `--prune` removes the page's screenshots that have no folder.
    - Google's API has no custom store listings: `appitool google product-pages` has the same subcommands but works on local folders only, and can't upload, read, or publish a page. Prepare one with `create -n "Winter" --copy-default` and `check --product-page winter`, then `export --product-page winter -o winter`; the user then uploads `winter/listing.csv` and adds the images in Play Console.
    - `export` writes the texts of all languages to one `listing.csv` in both stores. After it is edited in Excel or Numbers, `import --product-page <id> -f listing.csv --dry-run`, then the same without `--dry-run`, puts them back into the local text files. The text files are the source.
    - A page only takes iPhone and iPad images, languages the app already has, and one text, the promotional text. appitool never submits a page for review; that is done in App Store Connect.

    ## Safety

    - When a state-changing command offers `--dry-run` (uploads, downloads, deletes, syncs), run it first, show the plan, and continue only if it matches what was asked.
    - Never put secrets (key contents, passwords, tokens) on the command line or in output. Use environment variables or `.env`. Passing a file path is fine, for example `-g ./service-account.json` or `-k ./release.keystore`.
    - `appitool compliance review --send` sends a redacted extract of the project's source and store listing to an outside model. Run it only when the user asked for that; without `--send`, answer `review-prompt.md` yourself.
    - Destructive commands are skipped in CI mode (`--ci`, or detected from CI environment variables). Add `--no-ci` only when the user asked for that destructive action.
    - When a command fails, read its error and hint and fix the cause instead of retrying the same command.

    """
}
