# `appitool google`

Direct management of Google Play Console store visuals and resources via the Google Play Developer API v3.

All `google assets` subcommands (except `types` and `specs`) accept [`GooglePlayAppOptions`](/commands/overview#googleplayappoptions) (`-g, --google-key`, `--package-name`), falling back to `GOOGLE_KEY`, `GOOGLE_PACKAGE_NAME` in `.env`, or auto-detection from the local Android project.

The default local folder is `~/.appitool/assets/<package-name>/google/`. When [`STORE_ASSETS_PATH`](/guide/configuration#store-assets-apple-assets-google-assets) is set, it is `<STORE_ASSETS_PATH>/google/` instead (default paths below then refer to that folder).

> [!NOTE]
> **CI Guard:** Destructive subcommands (`assets delete`, `users delete`, `invitations cancel`, `users revoke`, `product-pages delete`) accept [`GlobalCIOptions`](/commands/overview#globalcioptions) (`--ci` / `--no-ci`) and are skipped as a no-op (exit code `0`) when running in CI mode. Pass `--no-ci` to force execution in CI.

## Synopsis

```bash
appitool google <resource> <action> [options]
```

## Subcommands Summary

| Domain | Subcommand | Description |
|:---|:---|:---|
| **Apps** | `apps list` | Lists apps accessible with the service account key (package name and Play Console title). |
| | `signing-certs list` | Shows SHA-1 / SHA-256 of Play App Signing certificates (incl. hybrid post-quantum) from Play-generated APKs or local certificate files. |
| **Releases** | `releases list` | Lists the releases of all tracks with their status, their review, and the languages of their notes. |
| | `releases update` | Sets the release notes of a release that is already on a track. |
| **Store Visuals (`assets`)** | `assets list` | Lists existing store screenshots and graphic assets by locale and image type. |
| | `assets upload` | Uploads PNG/JPEG screenshots, icons, feature graphics, or banners and commits an edit. |
| | `assets download` | Downloads store screenshots and graphics locally to `~/.appitool/assets/<package>/google/` (or `-o`). |
| | `assets delete` | Deletes an individual image by ID or all images of a given type for a locale. |
| | `assets types` | Lists all supported Google Play `imageType` keys, aliases, and descriptions. |
| | `assets specs` | Shows Google Play Console image specs (dimensions, aspect ratio, formats, file size, alpha, and count limits). |
| **Store Listing Text (`metadata`)** | `metadata list` | Shows title, short/full description, and video per language. |
| | `metadata download` | Writes listing text to `<locale>/metadata/<field>.txt` files. |
| | `metadata upload` | Sends changed fields in one edit and commits it. |
| **Product pages (`product-pages`)** | `product-pages list` | Lists local product pages (custom store listings) with store link, languages, and status. |
| | `product-pages check` | Shows a page's status and every problem found. |
| | `product-pages create` | Creates a page's local folder, empty or as a copy of the default listing. |
| | `product-pages update` | Changes a page's name. |
| | `product-pages delete` | Deletes a page's local folder. |
| | `product-pages export` | Makes the folder to enter in Play Console: images and `listing.csv`. |
| | `product-pages import` | Puts the texts of an edited `listing.csv` back into the text files. |
| **Users** | `users list` | Lists developer account users with account and per-app permissions. |
| | `users invite` | Invites a user (account permissions and/or access to one app). |
| | `users update` | Changes a user's account permissions or access expiration. |
| | `users delete` | Removes a user. |
| | `users grant` | Gives a user permissions for one app (creates or replaces the grant). |
| | `users revoke` | Removes a user's permissions for one app. |
| **Invitations** | `invitations list` | Lists pending or expired invitations. |
| | `invitations cancel` | Cancels a pending invitation. |

---

## Supported Store Visual Types

| CLI Key | Aliases | API `imageType` | Description |
|:---|:---|:---|:---|
| `phone` | `phone-screenshots`, `phone_screenshots` | `phoneScreenshots` | Phone screenshots (PNG/JPEG, 2–8 images) |
| `tablet7` | `seven-inch`, `7-inch`, `seven-inch-screenshots` | `sevenInchScreenshots` | 7-inch tablet screenshots (PNG/JPEG) |
| `tablet10` | `ten-inch`, `10-inch`, `ten-inch-screenshots` | `tenInchScreenshots` | 10-inch tablet screenshots (PNG/JPEG) |
| `tv` | `tv-screenshots`, `tv_screenshots` | `tvScreenshots` | Android TV screenshots (PNG/JPEG) |
| `wear` | `watch`, `wear-screenshots`, `wear_screenshots` | `wearScreenshots` | Wear OS screenshots (PNG/JPEG) |
| `icon` | `app-icon` | `icon` | High-res app icon (512x512 PNG/JPEG) |
| `feature-graphic` | `feature`, `feature_graphic` | `featureGraphic` | Feature graphic banner (1024x500 PNG/JPEG) |
| `tv-banner` | `banner`, `tv_banner` | `tvBanner` | Android TV banner (1280x720 PNG/JPEG) |

---

## Screenshots & Visuals (`appitool google assets`)

### `appitool google assets list`

Opens a temporary read-only Google Play edit session (deleted automatically after reading), lists configured store listing languages (or the specified `--locale`), and prints images for each matching `(language, imageType)` slot.

| Option | Description |
|:---|:---|
| `--locale <bcp47>` | Filter by BCP-47 language code (e.g. `en-US`, `tr-TR`). Omit to inspect all listing languages. |
| `-t, --type <type>` | Filter by image type (e.g. `phone`, `tablet7`, `feature-graphic`, `icon`). Omit to inspect all types. |

```bash
appitool google assets list --package-name com.example.app
appitool google assets list --locale en-US -t phone
```

### `appitool google assets upload`

Uploads PNG/JPEG screenshots and graphics to Google Play Console inside a single atomic edit transaction—either for flat image path(s) (`--locale` required, `-t` defaults to `phone`) or symmetrically from a `<locale>/<type>/` directory tree defaulting to `~/.appitool/assets/<package-name>/google/` (`--locale` and `-t` optional filters). If a target locale does not exist yet in Google Play, its store listing is automatically created in the same edit (using `<locale>/metadata/` when present and falling back to the default language listing for any missing required text fields) before uploading images.

| Option / Flag / Argument | Default | Description |
|:---|:---|:---|
| `--locale <bcp47>` | — | BCP-47 language code (e.g. `en-US`, `tr-TR`). Required for flat files; optional filter for `<locale>/<type>/` trees. |
| `-t, --type <type>` | `phone` (flat) / all (tree) | Target image type (`phone`, `tablet7`, `tablet10`, `tv`, `wear`, `icon`, `feature-graphic`, `tv-banner`). |
| `--replace` | `false` | Delete existing images in each target slot before uploading. For `<locale>/<type>/` trees, also writes each folder's sync manifest after a committed edit. |
| `--sync` | `false` | Mirror `<locale>/<type>/` folders onto their slots using `.appitool-manifest.json` in a single edit (see [Image sync](#image-sync)). Cannot be combined with `--replace`; requires a directory tree, not explicit files or a flat folder. |
| `--validate-only` | `false` | Validate the edit session (`edits.validate`) without committing changes. |
| `--changes-not-sent-for-review` | `false` | Commit changes without automatically sending them for Google Play review. |
| `--dry-run` | `false` | Validate local image files and preview target slots without contacting Google Play. With `--sync`, reads Google Play in a discarded edit and prints the sync plan. |
| `-f, --file <path>` | `$STORE_ASSETS_PATH/google/` or `~/.appitool/assets/<package-name>/google/` | PNG/JPEG file, flat directory, or `<locale>/<type>/` directory tree. Repeatable. |

```bash
# Bulk-upload all locales and image types from ~/.appitool/assets/<package-name>/google/
appitool google assets upload --replace

# Bulk-upload only phone screenshots across all locales in the default folder
appitool google assets upload -t phone --replace

# Replace phone screenshots for en-US from a flat directory
appitool google assets upload \
  --package-name com.example.app \
  --locale en-US \
  -t phone \
  --replace \
  -f ./screenshots/android/en-US/phone/

# Upload a feature graphic banner
appitool google assets upload \
  --package-name com.example.app \
  --locale en-US \
  -t feature-graphic \
  -f ./assets/feature-graphic.png

# Preview, then apply, only the local changes since the last download/sync
appitool google assets upload --sync --dry-run
appitool google assets upload --sync
```

Each image is logged as soon as Google Play has it. They go live together, when the edit is committed at the end:

```text
  ✅ [en-US | phone] 01-home.png: ID 1a2b3c (1/8)
```

If an image fails, the upload stops, and the error names the file and Google's reason. The edit isn't committed, so nothing changes on Google Play.

#### Image sync

`download`, `upload --replace` (directory trees), and `upload --sync` write a `.appitool-manifest.json` into each `<locale>/<type>/` folder. For every file it records the SHA-256 of the local file and Google Play's image `sha256`; remote images are matched by that hash.

Local files are classified the same way as for [`apple assets upload --sync`](/commands/apple#asset-sync): unchanged (including renamed with the same content), edited, new, and removed. Because Google Play has no reorder call and appends uploads, each slot is rebuilt from the first position that differs:

1. Keep the longest leading run of images that are unchanged and already in place.
2. Delete every remote image after that run.
3. Upload the remaining local files in file-name order (unchanged files after the first change are re-uploaded from the local file).

Examples: editing the 6th of 8 phone screenshots deletes and uploads 6–8; appending a new last file uploads only that file; editing the 1st file re-uploads the whole slot.

All slots are planned first; any planning error aborts before an edit with changes is opened. All changes are applied in one edit and committed once, so a failure leaves Google Play unchanged. Manifests are rewritten only after a successful commit (not with `--validate-only`).

| Rule | Behavior |
|:---|:---|
| No manifest, remote slot empty | Bootstrap: upload all files in file-name order and write the manifest. |
| No manifest, remote slot has images | Error: run `download` first or use `--replace`. |
| Manifest for a different slot | Error: run `download` again or delete the manifest and use `--replace`. |
| Remote image not in the manifest after the first change | Error (it cannot be re-uploaded): run `download` again or use `--replace`. |
| Limits | Phone 2–8, other screenshot types up to 8, `icon` / `feature-graphic` / `tv-banner` exactly 1. |

A `<locale>/<type>/` folder with no images is skipped, so emptying a folder does not clear its slot; use `google assets delete` for that.

### `appitool google assets download`

Downloads store screenshots and graphics from Google Play Console into `<output>/<locale>/<type>/01.<ext>` (rewriting CDN URLs to `=s0` for full original resolution). Opens a short-lived read-only edit session that is deleted before downloading binaries. By default, files are stored per project under `~/.appitool/assets/<package-name>/google/`.

Each slot folder also gets a `.appitool-manifest.json` for [`upload --sync`](#image-sync). Images written by a previous download that are no longer on Google Play are removed; other local images are kept and reported (`upload --sync` would add them).

| Option / Flag | Default | Description |
|:---|:---|:---|
| `--locale <bcp47>` | — | Filter by BCP-47 language code (e.g. `en-US`, `tr-TR`). Omit to download all listing languages. |
| `-t, --type <type>` | — | Filter by image type (e.g. `phone`, `tablet7`, `feature-graphic`, `icon`). Omit to download all types. |
| `-o, --output <dir>` | `~/.appitool/assets/<package-name>/google/` | Custom destination root directory. |
| `--dry-run` | `false` | Preview target local paths and CDN URLs without downloading files. |

```bash
# Download all Google Play visuals to ~/.appitool/assets/<package-name>/google/
appitool google assets download

# Download only en-US phone screenshots into a custom folder
appitool google assets download --package-name com.example.app --locale en-US -t phone -o ./downloads/android
```

### `appitool google assets delete`

Deletes a specific image by ID or all images of a given type for a locale in Google Play Console (guarded in CI mode).

| Option / Flag | Default | Description |
|:---|:---|:---|
| `--locale <bcp47>` | **Required** | BCP-47 language code (e.g. `en-US`, `tr-TR`). |
| `-t, --type <type>` | **Required** | Target image type (`phone`, `tablet7`, `tablet10`, `tv`, `wear`, `icon`, `feature-graphic`, `tv-banner`). |
| `--id <image-id>` | — | Specific Google Play image ID to delete (mutually exclusive with `--all`). |
| `--all` | `false` | Delete all images of the specified type for the language (mutually exclusive with `--id`). |
| `--changes-not-sent-for-review` | `false` | Commit changes without automatically sending them for Google Play review. |
| `--dry-run` | `false` | Preview matching image(s) without deleting or committing changes. |

```bash
# Preview images that would be removed
appitool google assets delete --locale en-US -t phone --all --dry-run

# Delete a single image by ID
appitool google assets delete --locale en-US -t phone --id AO7oq_example_id
```

### `appitool google assets types`

Prints all supported Google Play `imageType` keys, aliases, API names, and descriptions (no credentials required).

```bash
appitool google assets types
```

### `appitool google assets specs`

Shows Google Play Console image specs for store graphics and screenshots (requirement status, dimensions, aspect ratio, formats, maximum file size, alpha rules, and per-locale count limits; no credentials required).

| Option | Description |
|:---|:---|
| `-t, --type <kind>` | `screenshot`, `graphic`, or one image type (e.g. `phone`, `tablet7`, `icon`, `feature-graphic`). Omit to show all. |

```bash
appitool google assets specs
appitool google assets specs -t phone
appitool google assets specs -t graphic
```

---

## Metadata (`appitool google metadata`)

Manages Google Play store listing text as one plain-text file per field: `<root>/<locale>/metadata/<field>.txt`, where `<root>` is `$STORE_ASSETS_PATH/google/` or `~/.appitool/assets/<package-name>/google/` (the same folder as `google assets`; image commands ignore `metadata/` folders). Store listings have no versions, so there is one current set of files per language. Release notes ("What's new") belong to track releases on Google Play and are not part of listing metadata. The app category is not exposed by the Google Play Developer API (`edits.details` and `edits.listings` have no category field), so it is set in Play Console only.

| File | Field | Limit |
|:---|:---|:---|
| `title.txt` | Title | 30 |
| `short_description.txt` | Short description | 80 |
| `full_description.txt` | Full description | 4000 |
| `video.txt` | Promo video URL | — |

**App-level details** (one value for the app, `edits.details`) live in `<root>/metadata/<field>.txt`: `contact_email.txt`, `contact_phone.txt`, `contact_website.txt`, and `default_language.txt` (BCP-47, e.g. `en-US`).

### `appitool google metadata list`

Shows the app-level details (`[app]`) and every listing field per language with its character count and limit (read-only edit, discarded).

| Option | Description |
|:---|:---|
| `--locale <bcp47>` | Show only this language (app-level details are skipped). |

### `appitool google metadata download`

Writes each non-empty field to `<locale>/metadata/<field>.txt` and the app-level details to `metadata/<field>.txt`. Existing files are overwritten.

| Option / Flag | Default | Description |
|:---|:---|:---|
| `--locale <bcp47>` | — | Download only this language (app-level details are skipped). |
| `-o, --output <dir>` | `$STORE_ASSETS_PATH/google/` or `~/.appitool/assets/<package-name>/google/` | Metadata root directory. |
| `--dry-run` | `false` | Preview files without writing them. |

### `appitool google metadata upload`

Opens a single edit, reads the listings and app details from it, compares them with the local files (surrounding whitespace ignored), and creates any missing store listings (`PUT`) and patches only the fields that differ (`PATCH`) into that same edit, which is committed once. Because the values compared are the ones the updates apply to, changes made elsewhere in the meantime are not missed. Missing and empty files are ignored; for newly created languages, any missing required fields (`title`, `short_description`, `full_description`) are copied from the default language listing. Length limits and the format of changed values are checked before anything is written: `contact_email` must be an email address, `contact_website` and `video` must be `http(s)` URLs, and `default_language` must be a BCP-47 code such as `en-US` (unchanged values are not checked, and `contact_phone` is free text). Any error aborts the run; when there are no changes, with `--dry-run`, or on any error, the edit is discarded without being committed.

| Option / Flag / Argument | Default | Description |
|:---|:---|:---|
| `--locale <bcp47>` | — | Upload only this language (app-level details are skipped). |
| `--validate-only` | `false` | Validate the edit (`edits.validate`) without committing. |
| `--changes-not-sent-for-review` | `false` | Commit without automatically sending the changes for review. |
| `--dry-run` | `false` | Print the per-field changes without patching; the edit is discarded. |
| `-f, --file <dir>` | `$STORE_ASSETS_PATH/google/` or `~/.appitool/assets/<package-name>/google/` | Metadata root containing `<locale>/metadata/` folders. |

```bash
appitool google metadata download
appitool google metadata upload --dry-run
appitool google metadata upload
```

---

## Locales (`appitool google locales`)

Lists, adds, and removes Google Play store listing languages. All subcommands accept `GooglePlayAppOptions` (`-g, --google-key`, `--package-name`). Note: `google assets upload` (including `--sync`) and `google metadata upload` also automatically create missing Google Play store listings when a local `<locale>/` folder does not yet exist on Google Play, filling any missing required text fields from `<locale>/metadata/` or the default language listing.

### `appitool google locales list`

Lists all Google Play store listing languages, marking the default language (`[default]`) and showing each listing's title.

```bash
appitool google locales list --package-name com.example.app
```

### `appitool google locales create`

Adds a new store listing language (`PUT .../edits/{editId}/listings/{language}`). Any omitted required text fields (`--title`, `--short-description`, `--full-description`) are copied from the default language listing.

| Option / Flag | Default | Description |
|:---|:---|:---|
| `--locale <bcp47>` | **Required** | BCP-47 language code to add (e.g. `tr-TR`, `de-DE`, `fr-FR`). |
| `--title <text>` | Default listing's title | Localized app title (max 30 characters). |
| `--short-description <text>` | Default listing's short description | Localized short description (max 80 characters). |
| `--full-description <text>` | Default listing's full description | Localized full description (max 4000 characters). |
| `--validate-only` | `false` | Validate the edit (`edits.validate`) without committing. |
| `--changes-not-sent-for-review` | `false` | Commit without automatically sending changes for review. |
| `--dry-run` | `false` | Preview the listing that would be created without modifying Google Play. |

```bash
appitool google locales create --locale tr-TR
appitool google locales create --locale tr-TR --title "Uygulama" --dry-run
```

### `appitool google locales delete`

Removes a store listing language (`DELETE .../edits/{editId}/listings/{language}`). Guarded in CI mode. The app's default language cannot be deleted.

| Option / Flag | Default | Description |
|:---|:---|:---|
| `--locale <bcp47>` | **Required** | BCP-47 language code to remove (e.g. `tr-TR`, `de-DE`). |
| `--validate-only` | `false` | Validate the edit (`edits.validate`) without committing. |
| `--changes-not-sent-for-review` | `false` | Commit without automatically sending changes for review. |
| `--dry-run` | `false` | Preview which listing would be deleted without modifying Google Play. |

```bash
appitool google locales delete --locale tr-TR --dry-run
appitool google locales delete --locale tr-TR
```

### Supported Locale Codes

Sample BCP-47 locale codes (see [Google Play Console supported languages](https://support.google.com/googleplay/android-developer/answer/9844778) for the full list):

| Code | Language | Code | Language |
|:---|:---|:---|:---|
| `ar` | Arabic | `ja-JP` | Japanese |
| `ca` | Catalan | `ko-KR` | Korean |
| `cs-CZ` | Czech | `ms` | Malay |
| `da-DK` | Danish | `nl-NL` | Dutch |
| `de-DE` | German | `no-NO` | Norwegian |
| `el-GR` | Greek | `pl-PL` | Polish |
| `en-AU` | English (Australia) | `pt-BR` | Portuguese (Brazil) |
| `en-CA` | English (Canada) | `pt-PT` | Portuguese (Portugal) |
| `en-GB` | English (U.K.) | `ro` | Romanian |
| `en-IN` | English (India) | `ru-RU` | Russian |
| `en-SG` | English (Singapore) | `sk` | Slovak |
| `en-US` | English (U.S.) | `sv-SE` | Swedish |
| `en-ZA` | English (South Africa) | `th` | Thai |
| `es-419` | Spanish (Latin America) | `tr-TR` | Turkish |
| `es-ES` | Spanish (Spain) | `uk` | Ukrainian |
| `fi-FI` | Finnish | `vi` | Vietnamese |
| `fr-CA` | French (Canada) | `zh-CN` | Chinese (Simplified) |
| `fr-FR` | French | `zh-HK` | Chinese (Hong Kong) |
| `hi-IN` | Hindi | `zh-TW` | Chinese (Traditional) |
| `hr` | Croatian | | |
| `hu-HU` | Hungarian | | |
| `id` | Indonesian | | |
| `it-IT` | Italian | | |
| `iw-IL` | Hebrew | | |

---

## Apps

### `appitool google apps list`

Lists every app the service account can access, using the Play Developer Reporting API `apps.search` (`GET https://playdeveloperreporting.googleapis.com/v1beta1/apps:search`, all pages). Useful for finding package names (`GOOGLE_PACKAGE_NAME`) and checking that a key works. It does not return Play Console account IDs; no Google Play API exposes those (see [`GOOGLE_PLAY_ACCOUNT_ID`](/guide/configuration)).

Requires the **Google Play Developer Reporting API** to be enabled in the service account's Google Cloud project (HTTP 403 otherwise) and access to the apps in Play Console. The title is the one set in Play Console and may not be live yet.

| Option | Description |
|:---|:---|
| `-g, --google-key <key>` | Service account key (`GOOGLE_KEY`). |
| `-n, --name <text>` | Filter by app title (case-insensitive substring). |
| `-l, --limit <count>` | Maximum number of apps to show. |

```bash
appitool google apps list
appitool google apps list -n kokono
```

### `appitool google releases list`

Lists the releases of every track: name, version codes, status, share of users in a staged rollout, state in Google's review, and the languages that have release notes.

| Option | Default | Description |
|:---|:---|:---|
| `--package-name <name>` | `GOOGLE_PACKAGE_NAME` / Gradle project | Package name of the app (e.g. `com.example.app`). |
| `--track <track>` | All tracks | Only this track, e.g. `internal`, `alpha`, `beta`, `production`. |
| `--version-code <code>` | — | Only the release with this version code, on every track that has it. |
| `--status <status>` | — | Only releases with this status: `draft`, `inProgress` (staged rollout), `halted`, `completed`. |
| `--review <state>` | — | Only releases with this state in Google's review (see below). |

| Review | Meaning |
|:---|:---|
| `draft` | Can still be edited. |
| `not-sent-for-review` | Ready, but you have to send it. |
| `queued` | Waits until the present review is done. |
| `in-review` | Google is reviewing it. |
| `approved-not-published` | Approved, but users don't have it until you publish it in Play Console. |
| `not-approved` | Rejected. The reason is only in Google's email and in Play Console, not in its API. |
| `published` | Available on the track, also for a part of the users or halted. |

The status `completed` only means that the release isn't a staged rollout. Look at the review to see whether users have it.

```bash
appitool google releases list
appitool google releases list --track production
appitool google releases list --version-code 42
appitool google releases list --review not-approved
```

### `appitool google releases update`

Sets the release notes of a release that is already on a track. It replaces the text of one language. Other languages, the other releases of the track and the rollout stay as they are. Google Play keeps notes per track: a release that is on two tracks has two texts.

| Option / Flag | Default | Description |
|:---|:---|:---|
| `--release-notes <text>` | — | The text (required). Google Play checks its length. |
| `--notes-locale <locale>` | `en-US` | Language of the text (e.g. `tr-TR`). |
| `--track <track>` | `internal` | Track of the release. |
| `--version-code <code>` | Highest on the track | Version code of the release. |
| `--package-name <name>` | `GOOGLE_PACKAGE_NAME` / Gradle project | Package name of the app (e.g. `com.example.app`). |
| `--validate-only` | `false` | Let Google Play check the change without saving it. |
| `--changes-not-sent-for-review` | `false` | Commit the change without sending it for review automatically. |
| `--dry-run` | `false` | Show the release and both texts without changing anything. |

```bash
# Notes for the latest release on the internal track
appitool google releases update --release-notes "Faster start, fixed login"

# Turkish notes of one production release, preview first
appitool google releases update --track production --version-code 42 \
  --notes-locale tr-TR --release-notes "Daha hızlı açılış" --dry-run
```

### `appitool google signing-certs list`

Shows the SHA-1 and SHA-256 fingerprints of the certificates Play App Signing uses, e.g. for Firebase, Google Sign-In, or `assetlinks.json`. Play Console's certificate download can contain three certificates: `deployment_cert.der` (app signing, RSA), `hybrid_classical_cert.der` (RSA), and `hybrid_pqc_cert.der` (post-quantum ML-DSA); all are covered.

**From the API (default):**

1. Reads the Play-generated APKs of a version code (`GET applications/{package}/generatedApks/{versionCode}`), grouped by signing key; the API reports each key's certificate SHA-256.
2. Downloads the smallest Play-generated APK per signing key (a config split of a few KB when available, otherwise a standalone or universal APK; held in memory only) and reads every certificate from its APK Signing Block — v2, v3, v3.1, the `hybrid` block (`0x70E1C89F`, Play's classical + post-quantum certificates; not in Android's public docs, identified from Play-generated APKs), and other unknown blocks (shown as `block 0x…`) — then prints SHA-1, SHA-256, and the algorithm (RSA, ECDSA, ML-DSA-44/65/87) of each and whether it matches the API's SHA-256.

Generated APKs exist for app bundles (AAB) uploaded with Play App Signing, so the API mode needs at least one uploaded AAB: with no release on any track the command exits with an explanation (pass `--version-code` for a bundle uploaded but not yet in a release). The service account needs release access to the app (HTTP 403 otherwise). The upload key certificate is not available through the API; it is your own keystore's certificate (`appitool match android`).

**From local files (`-f`):** fingerprints certificate files directly (DER `.der`/`.cer`/`.crt` or PEM `.pem`; folders are expanded), without any API call — for example the folder Play Console's certificate download creates. A fingerprint is the hash of the DER bytes, so this also works for post-quantum certificates that older tools such as `openssl` cannot parse.

| Option / Flag | Default | Description |
|:---|:---|:---|
| `--package-name <name>` | `GOOGLE_PACKAGE_NAME` / project | App to inspect (API mode). |
| `--version-code <code>` | Highest version code on your tracks | Version code whose generated APKs are read. |
| `--sha256-only` | `false` | Only print the API's SHA-256 values (no APK download, no SHA-1). |
| `-f, --file <path>` | — | Certificate file or folder to fingerprint locally (repeatable). Skips the API. |
| `-g, --google-key <key>` | `GOOGLE_KEY` | Service account key (API mode). |

```bash
# Fingerprints from Play (latest version code)
appitool google signing-certs list

# Fingerprints of the certificates downloaded from Play Console
appitool google signing-certs list -f ~/Downloads/certificates
```

---

## Users & Invitations

Manages Play Console users of the developer account through the Play Developer API `users` and `grants` resources. A user has account-wide permissions (`developerAccountPermissions`) and per-app grants (`appLevelPermissions`). Google has no separate invitation object: an invited user has `accessState` `INVITED` (or `INVITATION_EXPIRED`) until they accept.

All user commands accept `-g, --google-key` (`GOOGLE_KEY`) and `--account-id <id>` (`GOOGLE_PLAY_ACCOUNT_ID`): your Play Console account ID, the number in `play.google.com/console/developers/<id>` (not the Google Cloud project, service account, or package name). The service account needs the **Manage users and permissions** (admin) permission in Play Console; API errors are shown with a likely cause (e.g. 403 → missing permission or wrong account ID).

**Permission values** are comma-separated and case-insensitive, written as `can-see-all-apps` or `CAN_SEE_ALL_APPS`:

- Account-wide (`--permissions` on `users invite` / `users update`; the `_GLOBAL` suffix is optional): `can-see-all-apps`, `can-view-financial-data`, `can-manage-permissions`, `can-edit-games`, `can-publish-games`, `can-reply-to-reviews`, `can-manage-public-apks`, `can-manage-track-apks`, `can-manage-track-users`, `can-manage-public-listing`, `can-manage-draft-apps`, `can-create-managed-play-apps`, `can-change-managed-play-setting`, `can-manage-orders`, `can-manage-app-content`, `can-view-non-financial-data`, `can-view-app-quality`, `can-manage-deeplinks`, `can-view-connected-apps`, `can-edit-connected-apps`.
- Per app (`--app-permissions` on `users invite`, `--permissions` on `users grant`): `can-access-app`, `can-view-financial-data`, `can-manage-permissions`, `can-reply-to-reviews`, `can-manage-public-apks`, `can-manage-track-apks`, `can-manage-track-users`, `can-manage-public-listing`, `can-manage-draft-apps`, `can-manage-orders`, `can-manage-app-content`, `can-view-non-financial-data`, `can-view-app-quality`, `can-manage-deeplinks`.

Some of these values are returned by the live API but missing from Google's API spec; they are accepted as well.

| Command | Options | Notes |
|:---|:---|:---|
| `users list` | `-e, --email`, `-l, --limit` | Users who accepted (state `ACCESS_GRANTED` / `ACCESS_EXPIRED`), with account permissions, expiration, and per-app grants. |
| `invitations list` | `-e, --email`, `-l, --limit` | Users in `INVITED` / `INVITATION_EXPIRED` state. |
| `users invite` | `-e, --email` (required), `--permissions`, `--package-name` + `--app-permissions`, `--expiration <iso8601>` | At least one of `--permissions` or `--app-permissions` is required; `--package-name` and `--app-permissions` go together. The app grant is created right after the invitation. |
| `users update` | `-e, --email` (required), `--permissions`, `--expiration <iso8601>` | Replaces the account-wide permissions and/or sets a new (future) expiration. Per-app permissions use `users grant` / `users revoke`. |
| `users delete` | `-e, --email` (required) | Removes the user. Destructive (CI-guarded). |
| `invitations cancel` | `-e, --email` (required) | Only for users who have not accepted yet; otherwise use `users delete`. Destructive (CI-guarded). |
| `users grant` | `-e, --email` (required), `--package-name` (`GOOGLE_PACKAGE_NAME` / project), `--permissions` (required) | Creates the app grant, or replaces its permissions if the user already has one. The user must exist (invite first). |
| `users revoke` | `-e, --email` (required), `--package-name` | Removes the user's grant for that app. Destructive (CI-guarded). |

```bash
appitool google users list
appitool google users invite -e dev@example.com --package-name com.example.app --app-permissions can-access-app,can-manage-track-apks
appitool google users grant -e dev@example.com --permissions can-access-app,can-reply-to-reviews
appitool google users update -e dev@example.com --expiration 2027-01-01T00:00:00Z
appitool google invitations cancel -e dev@example.com
```

---

## Product Pages (`appitool google product-pages`)

Prepares [custom store listings](https://support.google.com/googleplay/android-developer/answer/9867158): extra versions of an app's Google Play page, each with its own link, texts, and images. The command has the same name and subcommands as [`apple product-pages`](/commands/apple#product-pages-appitool-apple-product-pages).

> [!IMPORTANT]
> The Google Play Developer API has no custom store listings. These commands work on **local folders only**: they can't read, upload, or publish a page in Play Console. `export` prepares everything you need to enter it there. Only `create --copy-default` contacts Google Play, to read the default listing.

Pages live in `~/.appitool/assets/<package-name>/google-product-pages/<id>/` (`<STORE_ASSETS_PATH>/google-product-pages/<id>/` when set), next to `google/`, so uploads to the default listing never read them:

```text
google-product-pages/winter-sale/
├── page.json                     # name, default language, last export
└── en-US/
    ├── metadata/title.txt        # also short_description.txt, full_description.txt
    ├── phone/01.png              # the image types of `google assets types`
    ├── icon/01.png
    └── feature-graphic/01.png
```

**ID:** the `listing=` part of the store link (`https://play.google.com/store/apps/details?id=<package>&listing=<id>`). It is made from the name (`Winter Sale` → `winter-sale`) or given with `--id`, has only `a-z`, `0-9`, `.`, `-`, `_`, and `~`, and can't change later. `playintegrity` is reserved by Google.

| Status | Meaning |
|:---|:---|
| `missing` | There is no local page with that name or ID. |
| `invalid` | The page has problems. `export` refuses it. |
| `ready` | Complete, and changed since the last export or never exported. |
| `exported` | Complete and the same as at the last export. It doesn't say whether the page is live. |

All subcommands take `--package-name` (default `GOOGLE_PACKAGE_NAME` / local Android project).

### `appitool google product-pages list`

| Option / Flag | Default | Description |
|:---|:---|:---|
| `--product-page <id\|name>` | all pages | Show only one page. |
| `--json` | `false` | Print [JSON](#google-product-pages-json): an array with one object per page. |

### `appitool google product-pages check`

Shows a page's status and every problem. The exit code is `0` for every status; with `--status` it is `1` when the status differs.

| Option / Flag | Default | Description |
|:---|:---|:---|
| `-n, --name <name>` / `--product-page <id>` | `Appitool` | Page to check. |
| `--status <status>` | — | Expected status: `missing`, `invalid`, `ready`, or `exported`. |
| `--json` | `false` | Print [JSON](#google-product-pages-json). |

- **Problems** (`invalid`): a missing or too long text in any language, images that don't match `google assets specs` (size, format, file size, count), a missing icon, feature graphic, or phone screenshots in the default language, a default language without a folder, and unknown folders.
- **Warnings:** languages the locally stored default listing has and the page lacks (Google doesn't translate custom listings), PNG images with an alpha channel, and more than 50 local pages (Google's limit).

### `appitool google product-pages create`

Creates the page's folder. It creates something or fails; it never does nothing. A folder that already has files but no `page.json`, e.g. rendered by [`marketing batch`](/commands/marketing#batch-manifest), becomes a page and keeps its files.

| Option / Flag | Default | Description |
|:---|:---|:---|
| `-n, --name <name>` | `Appitool` | Name of the page. |
| `--id <id>` | made from the name | ID of the page. |
| `--locale <bcp47>` | the default listing's | Default language of the page. Without `--copy-default` it is read from the locally stored default listing, and required when there is none. |
| `--copy-default` | `false` | Copy the texts and images of the default listing from Google Play (needs `-g, --google-key` / `GOOGLE_KEY`). A video isn't copied. |
| `--dry-run` | `false` | Show what would be created. Can't be combined with `--json`. |
| `--json` | `false` | Print [JSON](#google-product-pages-json). |

### `appitool google product-pages update`

| Option / Flag | Default | Description |
|:---|:---|:---|
| `--id <id>` | *(Required)* | Page to change. |
| `-n, --name <name>` | *(Required)* | New name. |
| `--dry-run` | `false` | Show what would change. |

### `appitool google product-pages delete`

Deletes the page's local folder with its texts and images. The page in Play Console stays. Destructive: skipped in CI mode unless `--no-ci` is passed.

| Option / Flag | Default | Description |
|:---|:---|:---|
| `--id <id>` | *(Required)* | Page to delete. |
| `--dry-run` | `false` | Show what would be deleted. |
| `--ci` / `--no-ci` | auto | CI guard (see [`GlobalCIOptions`](/commands/overview#globalcioptions)). |

### `appitool google product-pages export`

Makes one folder with everything Play Console needs: `<locale>/<type>/` with the images numbered in store order and one `listing.csv` with the texts of all languages. It also shows what changed since the last export. Then, in Play Console:

1. Open **Grow users > Store presence > Store listings** and create a custom listing, or open the one you have. Target it by URL with the page's ID as the parameter.
2. Upload `listing.csv` as the file with your translations. Gemini fills in each language; compare the texts, because it may have changed one.
3. Add the images of each language in the order of their numbers, then review and submit.

| Option / Flag | Default | Description |
|:---|:---|:---|
| `--product-page <id\|name>` | *(Required)* | Page to export. |
| `--locale <bcp47>` | all languages | Export only this language. The page doesn't become `exported`. |
| `-o, --output <dir>` | `./google-product-page-<id>` | Output folder. It must be new or empty; an export never replaces files. |
| `--dry-run` | `false` | Show what would be exported. |

### `appitool google product-pages import`

Puts the texts of an edited `listing.csv` back into the page's text files. Only local files change.

| Option / Flag | Default | Description |
|:---|:---|:---|
| `--product-page <id\|name>` | *(Required)* | Page to change. |
| `-f, --file <csv>` | *(Required)* | The edited file. |
| `--locale <bcp47>` | all languages | Import only this language. |
| `--dry-run` | `false` | Show which texts would change. |

```bash
appitool google product-pages create -n "Winter Sale" --copy-default
appitool google product-pages check --product-page winter-sale
appitool google product-pages export --product-page winter-sale -o winter
# edit winter/listing.csv in Excel or Numbers, save it as CSV (UTF-8)
appitool google product-pages import --product-page winter-sale -f winter/listing.csv
appitool google product-pages export --product-page winter-sale -o winter-2
```

### listing.csv

One row per language, one column per text: `language,title,short_description,full_description` for Google, `language,promotional_text` for Apple. The text files stay the source: `export` makes the CSV from them, and `import` brings changes back.

- An empty cell, a missing column, or a missing language changes nothing, and nothing is ever deleted. A new language gets its folder.
- The file must be UTF-8 (`CSV UTF-8` in Excel, `Unicode (UTF-8)` in Numbers). The separator is `,` or `;`, which Excel uses in regions with a decimal comma.
- The whole file is checked before the first change. Unknown columns, duplicate or invalid languages, too long texts, and formula errors such as `#NAME?` (Excel can take a text starting with `-`, `+`, or `=` for a formula) are errors that name the row and column.
- Images aren't imported.

### Google Product Pages JSON

`check` and `create` print one object, `list` an array of them. `page` is `null` when the status is `missing`. Only the JSON goes to standard output; messages and errors go to standard error.

```json
{
  "page": {
    "defaultLanguage": "en-US",
    "folder": "/path/to/google-product-pages/winter-sale",
    "id": "winter-sale",
    "images": 8,
    "languages": ["en-US", "tr-TR"],
    "name": "Winter Sale",
    "problems": [],
    "url": "https://play.google.com/store/apps/details?id=com.example.app&listing=winter-sale",
    "warnings": []
  },
  "status": "ready"
}
```
