# `appitool apple`

Direct management of Apple App Store Connect and Apple Developer Portal resources via the App Store Connect OpenAPI client.

All `apple` subcommands accept [`AppleCredentialsOptions`](/commands/overview#applecredentialsoptions) (`--apple-key-id`, `--apple-issuer-id`, `--apple-key`), falling back to `APPLE_KEY_ID`, `APPLE_ISSUER_ID`, and `APPLE_KEY` in `.env` / environment variables.

> [!NOTE]
> **CI Guard:** Destructive subcommands (`identifiers delete`, `profiles delete`, `profiles prune`, `certificates delete`, `certificates prune`, `devices disable`, `users delete`, `invitations cancel`, `versions delete`, `assets delete`, and `product-pages delete`) accept [`GlobalCIOptions`](/commands/overview#globalcioptions) (`--ci` / `--no-ci`) and are skipped as a no-op (exit code `0`) when running in CI mode. Pass `--no-ci` to force execution in CI.

## Synopsis

```bash
appitool apple <resource> <action> [options]
```

## Subcommands Summary

| Category | Subcommands |
|:---|:---|
| **Apps** | `apps list` |
| **Builds** (TestFlight) | `builds list`, `builds update` |
| **Versions** | `versions list`, `versions create`, `versions delete` |
| **App / Bundle Identifiers** | `identifiers list`, `identifiers create`, `identifiers delete`, `capabilities list` |
| **Provisioning Profiles** | `profiles list`, `profiles create`, `profiles delete`, `profiles prune` |
| **Certificates** | `certificates list`, `certificates create`, `certificates delete`, `certificates prune` |
| **Devices** | `devices list`, `devices create`, `devices disable` |
| **Users** | `users list`, `users invite`, `users update`, `users delete` |
| **Invitations** | `invitations list`, `invitations cancel` |
| **Assets** (screenshots, product page header, search results) | `assets list`, `assets upload`, `assets download`, `assets delete`, `assets types`, `assets specs` |
| **Product pages** (custom product pages) | `product-pages list`, `product-pages check`, `product-pages create`, `product-pages update`, `product-pages delete`, `product-pages export`, `product-pages import` |
| **Metadata** (name, subtitle, description, keywords, promotional text, what's new, URLs) | `metadata list`, `metadata download`, `metadata upload` |
| **Categories** (App Store category IDs for metadata) | `categories list` |

---

## Apps

### `appitool apple apps list`

Lists applications registered in App Store Connect (name, bundle ID, App ID, SKU, primary locale).

| Option | Description |
|:---|:---|
| `-b, --bundle-id <id>` | Filter by bundle identifier (e.g. `com.example.app`). |
| `-n, --name <name>` | Filter by application name. |
| `-l, --limit <count>` | Maximum number of items to return (omit to fetch all). |

```bash
appitool apple apps list
appitool apple apps list -b com.example.app
```

### `appitool apple builds list`

Lists the uploaded builds of an app, latest first: version and build number, upload date (local time), and status. Builds that App Store Connect is still processing and builds that it rejected (with its reasons) are listed too.

| Status | Meaning |
|:---|:---|
| `ready` | Processed. It can have notes and be tested. |
| `processing` | Uploaded, but App Store Connect isn't done with it. |
| `rejected` | App Store Connect refused the build. Apple's own state follows: `(failed)` or `(invalid)`. |
| `expired` | Processed, but too old for TestFlight. |

Below a rejected build are the reasons, as code and text from Apple. Apple doesn't document how `failed` and `invalid` differ, so the reasons say more than the state. When its API has none, look at Apple's email, or in App Store Connect under **TestFlight → Build Uploads**.

| Option | Default | Description |
|:---|:---|:---|
| `-b, --bundle-id <id>` / `--app-id <id>` | `APPLE_BUNDLE_ID` / Xcode project | Bundle ID (e.g. `com.example.app`) or numeric App Store Connect ID of the app. |
| `-p, --platform <platform>` | `ios` | `ios`, `macos`, `tvos`, `visionos`. |
| `--app-version <x.y.z>` | — | Only builds of this version. |
| `--build-number <number>` | — | Only builds with this build number. |
| `--status <status>` | — | Only builds with this status: `ready`, `processing`, `rejected`, `expired`. Looks at the latest 200 builds that match the other options. |
| `-l, --limit <count>` | `10` | Maximum number of builds (1-200). |

```bash
appitool apple builds list
appitool apple builds list -b com.example.app --app-version 1.2.0
appitool apple builds list --status processing
```

### `appitool apple builds update`

Sets the TestFlight "What to Test" notes of a build that is already uploaded, for example when [`flow ios`](/commands/flow) couldn't wait for App Store Connect. It replaces the text of one language and leaves the other languages alone. The chosen build, its present text and the new one are printed.

| Option / Flag | Default | Description |
|:---|:---|:---|
| `--release-notes <text>` | — | The text (required). |
| `--notes-locale <locale>` | `en-US` | Language of the text. |
| `--build-number <number>` | Latest upload | Build to change. Rejected builds are skipped when it is omitted. |
| `--app-version <x.y.z>` | — | Version of the build. Needed when several versions have the same build number. |
| `-b, --bundle-id <id>` / `--app-id <id>` | `APPLE_BUNDLE_ID` / Xcode project | Bundle ID (e.g. `com.example.app`) or numeric App Store Connect ID of the app. |
| `-p, --platform <platform>` | `ios` | `ios`, `macos`, `tvos`, `visionos`. |
| `--wait-processing` / `--no-wait-processing` | `false` (`--no-wait-processing`) | Wait if App Store Connect is still processing the build. Without it, the command stops with an error. |
| `--processing-timeout <minutes>` | `30` | How long `--wait-processing` waits (1-1440). |
| `--dry-run` | `false` | Show the build and both texts without changing anything. |

It changes nothing and exits with an error when no build matches, when several match, when the build is still processing or was rejected, and when the text is empty.

```bash
# Notes for the latest build
appitool apple builds update --release-notes "Faster start, fixed login"

# Turkish notes for one build, waiting until it can have them
appitool apple builds update -b com.example.app --app-version 1.2.0 --build-number 42 \
  --notes-locale tr --release-notes "Daha hızlı açılış" --wait-processing
```

### `appitool apple versions list`

Lists the App Store versions of an app, newest first: version, build, status, and what was sent to App Review with its date, state and items. Reviews without a version, e.g. of product pages, come at the end when there is no filter.

| Option | Default | Description |
|:---|:---|:---|
| `-b, --bundle-id <id>` / `--app-id <id>` | `APPLE_BUNDLE_ID` / Xcode project | Bundle ID (e.g. `com.example.app`) or numeric App Store Connect ID of the app. |
| `-p, --platform <platform>` | `ios` | `ios`, `macos`, `tvos`, `visionos`. |
| `--app-version <x.y.z>` | — | Only this version. |
| `--status <status>` | — | Only versions with this status now. |
| `-l, --limit <count>` | `10` | Maximum number of versions (1-200). |

```bash
appitool apple versions list
appitool apple versions list -b com.example.app --status rejected
```

```text
  • 1.1.0  build 11  metadata-rejected
      review 2026-12-02 10:00  unresolved-issues  items: 1 rejected, 2 approved
      Apple's API gives no reason. See its email, or App Store Connect → App Review.
  • 1.0.0  build 10  ready-for-distribution
      review 2026-12-01 10:00  complete  items: 1 approved
```

- **Status:** Apple's own names, in lower case: `accepted`, `developer-rejected`, `in-review`, `invalid-binary`, `metadata-rejected`, `pending-apple-release`, `pending-developer-release`, `prepare-for-submission`, `processing-for-distribution`, `ready-for-distribution`, `ready-for-review`, `rejected`, `replaced-with-new-version`, `waiting-for-export-compliance`, `waiting-for-review`.
- **Reason of a rejection:** only in Apple's email and in App Store Connect. Its API doesn't have the message.
- **Earlier rejections** can disappear: after you send a rejected version again, Apple may show only the new date and state. Old versions can have no review at all.
- For uploads that Apple refused before any review, see [`builds list`](#appitool-apple-builds-list).

### `appitool apple versions create`

Creates a new App Store version (`POST /v1/appStoreVersions`). App Store Connect copies the previous version's texts and screenshots into it, and an editable app info becomes available, so [`apple metadata`](#metadata-appitool-apple-metadata) and [`apple assets`](#assets-appitool-apple-assets) can edit it right away.

**Version string:**

- **`--app-version` given:** that version is created as-is. App Store Connect validates it; if it rejects the request, the command exits with Apple's error message plus a likely cause (e.g. HTTP 409: another version is still editable or the version already exists; 400/422: invalid or not higher than the latest version; 401/403: API key role). The Xcode project is not changed.
- **`--app-version` omitted:**
  1. If a version is already editable for the platform (App Store Connect allows only one), the command stops and names it — nothing is changed.
  2. The Xcode project's `MARKETING_VERSION` is used when it is higher than every existing App Store version (or when the app has no versions yet).
  3. Otherwise (project version lower or equal, or no project found), the latest App Store version's patch number is bumped (`1.0.8` → `1.0.9`). When a project was found, its `MARKETING_VERSION` is set to the new version **after** App Store Connect accepted it (all distributable targets; literal `CFBundleShortVersionString` values in `Info.plist` are pointed at `$(MARKETING_VERSION)`; `.xcconfig` files are not changed).

| Option / Flag | Default | Description |
|:---|:---|:---|
| `--app-version <x.y.z>` | Xcode project / bumped latest (see above) | Version string to create. |
| `-b, --bundle-id <id>` / `--app-id <id>` | `APPLE_BUNDLE_ID` / Xcode project | Target app. |
| `-p, --platform <platform>` | `ios` | `ios`, `macos`, `tvos`, `visionos`. |
| `--release-type <type>` | App Store Connect default | `manual`, `after-approval`, or `scheduled`. |
| `--release-date <iso8601>` | — | Earliest release date; required for and only allowed with `--release-type scheduled`. |
| `--copyright <text>` | — | Copyright text. |
| `--project <path>` / `--workspace-path <path>` | `XCODE_PROJECT` / `XCODE_WORKSPACE` / auto-detected | Xcode project used for the default version and the `MARKETING_VERSION` update. |
| `--dry-run` | `false` | Show the version that would be created (and whether the project would be updated) without changing anything. |

```bash
# Use the Xcode project version, or bump the latest App Store version
appitool apple versions create --dry-run
appitool apple versions create

# Create an explicit version that is released automatically after approval
appitool apple versions create --app-version 2.0.0 --release-type after-approval
```

### `appitool apple versions delete`

Deletes an App Store version that is still being prepared (`DELETE /v1/appStoreVersions/{id}`), including its localized texts, screenshots, and App Review details. Asset Library images stay in the library, and a `MARKETING_VERSION` bumped by `versions create` is not reverted. Destructive: skipped in CI mode unless `--no-ci` is passed.

- Without `--app-version`, the platform's editable version is deleted; if there is none, nothing happens.
- With `--app-version`, that version must exist and be editable; live, in-review, or released versions are refused before calling App Store Connect.
- App Store Connect makes the final decision (it generally only removes versions that were never submitted for review); its error is shown with a likely cause.

| Option / Flag | Default | Description |
|:---|:---|:---|
| `--app-version <x.y.z>` | Current editable version | Version to delete. |
| `-b, --bundle-id <id>` / `--app-id <id>` | `APPLE_BUNDLE_ID` / Xcode project | Target app. |
| `-p, --platform <platform>` | `ios` | `ios`, `macos`, `tvos`, `visionos`. |
| `--dry-run` | `false` | Show which version would be deleted. |
| `--ci` / `--no-ci` | auto | CI guard (see [`GlobalCIOptions`](/commands/overview#globalcioptions)). |

```bash
appitool apple versions delete --dry-run
appitool apple versions delete --app-version 1.0.9
```

---

## Bundle Identifiers & Capabilities

### `appitool apple identifiers list`

Lists App/Bundle Identifiers registered on Apple Developer Portal.

| Option | Description |
|:---|:---|
| `-b, --bundle-id <id>` | Filter by bundle identifier. |
| `-l, --limit <count>` | Maximum number of items to return. |

```bash
appitool apple identifiers list
```

### `appitool apple identifiers create`

Registers a new App/Bundle Identifier with optional capabilities on Apple Developer Portal.

| Option | Default | Description |
|:---|:---|:---|
| `-b, --bundle-id <id>` | — | App/Bundle identifier (e.g. `com.example.app`). |
| `-n, --name <name>` | Bundle ID | Description or name of the App Identifier. |
| `-p, --platform <platform>` | `universal` | Platform: `universal`, `ios`, or `macos`. |
| `--capabilities <list>` | — | Comma-separated capability keys (e.g. `push-notifications,in-app-purchase`). |

```bash
appitool apple identifiers create \
  -b com.example.app \
  -n "Example App" \
  --capabilities "push-notifications,sign-in-with-apple,associated-domains"
```

### `appitool apple identifiers delete`

Deletes an App/Bundle Identifier from Apple Developer Portal. Any provisioning profiles tied to the identifier are invalidated by Apple. Bundle IDs actively linked to an App Store Connect App record cannot be deleted.

| Option | Description |
|:---|:---|
| `-b, --bundle-id <id>` | App/Bundle identifier to delete (required). |

```bash
appitool apple identifiers delete -b com.example.app
```

### `appitool apple capabilities list`

- When called **without `-b`**: Lists all 28 supported capability keys and their App Store Connect enum names (no credentials required).
- When called **with `-b, --bundle-id <id>`**: Queries Apple Developer Portal and lists capabilities enabled for that Bundle ID.

```bash
# List all supported capability keys
appitool apple capabilities list

# Inspect capabilities enabled for an existing App ID
appitool apple capabilities list -b com.example.app
```

#### Supported Capability Keys

| Category | CLI Key (Aliases) | API Enum | Description |
|:---|:---|:---|:---|
| **Push & Communication** | `push-notifications` (`push`) | `PUSH_NOTIFICATIONS` | APNs remote push notifications |
| | `inter-app-audio` | `INTER_APP_AUDIO` | Real-time audio streaming with host apps |
| | `coremedia-hls-low-latency` | `COREMEDIA_HLS_LOW_LATENCY` | Low-Latency HTTP Live Streaming (HLS) |
| **Authentication & Security** | `sign-in-with-apple` (`apple-sign-in`, `apple-id-auth`) | `APPLE_ID_AUTH` | Sign in with Apple authentication |
| | `data-protection` | `DATA_PROTECTION` | Hardware-based file-level encryption |
| | `autofill-credential-provider` | `AUTOFILL_CREDENTIAL_PROVIDER` | AutoFill password manager extensions |
| **App Integration & Domains** | `associated-domains` | `ASSOCIATED_DOMAINS` | Universal Links, App Clips, Web Credentials |
| | `app-groups` | `APP_GROUPS` | Shared container access for App Extensions & Widgets |
| | `icloud` | `ICLOUD` | CloudKit database and iCloud document storage |
| | `game-center` | `GAME_CENTER` | Game Center leaderboards, achievements & multiplayer |
| | `in-app-purchase` (`iap`) | `IN_APP_PURCHASE` | In-App Purchases & StoreKit |
| **Payments & Wallet** | `apple-pay` | `APPLE_PAY` | Apple Pay in-app payment processing |
| | `wallet` (`passbook`) | `WALLET` | Passes, tickets, and boarding passes in Apple Wallet |
| **Hardware & Networking** | `nfc-tag-reading` (`nfc`) | `NFC_TAG_READING` | Near Field Communication (NFC) tag reading |
| | `access-wifi-information` (`wifi-info`) | `ACCESS_WIFI_INFORMATION` | Access current Wi-Fi network SSID/BSSID |
| | `hot-spot` | `HOT_SPOT` | Wi-Fi HotSpot network configuration |
| | `personal-vpn` | `PERSONAL_VPN` | Personal VPN tunnels and connections |
| | `network-extensions` | `NETWORK_EXTENSIONS` | Custom network tunnels, DNS proxies, content filters |
| | `network-custom-protocol` | `NETWORK_CUSTOM_PROTOCOL` | Custom network protocol extensions |
| | `multipath` | `MULTIPATH` | Multipath TCP for concurrent Wi-Fi and Cellular data |
| | `wireless-accessory-configuration` | `WIRELESS_ACCESSORY_CONFIGURATION` | MFi accessory Wi-Fi configuration |
| **Health & Home** | `healthkit` | `HEALTHKIT` | HealthKit health and fitness records |
| | `homekit` | `HOMEKIT` | HomeKit smart home automation & accessories |
| **Siri & Maps & System** | `sirikit` | `SIRIKIT` | SiriKit voice shortcuts and intents |
| | `maps` | `MAPS` | MapKit turn-by-turn routing and directions |
| | `classkit` | `CLASSKIT` | ClassKit student progress & educational activities |
| | `system-extension-install` | `SYSTEM_EXTENSION_INSTALL` | macOS system extensions & driver extensions |
| | `user-management` | `USER_MANAGEMENT` | Multi-user management on Shared iPad |

---

## Provisioning Profiles

### `appitool apple profiles list`

Lists provisioning profiles on Apple Developer Portal (name, Portal ID, UUID, type, state, expiration date).

| Option | Description |
|:---|:---|
| `-n, --name <name>` | Filter by provisioning profile name. |
| `-l, --limit <count>` | Maximum number of items to return. |

### `appitool apple profiles create`

Creates and optionally downloads a provisioning profile on Apple Developer Portal.

| Option | Default | Description |
|:---|:---|:---|
| `-b, --bundle-id <id>` | **Required** | Application Bundle Identifier. |
| `-n, --name <name>` | `match <type> <bundle-id>` | Provisioning profile name. |
| `-t, --type <type>` | `appstore` | Profile type: `appstore`, `development`, `adhoc`, `enterprise`, `developer_id`. |
| `-p, --platform <platform>` | `ios` | Target platform: `ios`, `macos`, `tvos`, `catalyst`. |
| `--certificate-id <id>` | First active matching cert | Certificate Portal ID to embed in the profile. |
| `--device-ids <ids>` | All enabled matching devices | Comma-separated device Portal IDs for `development`/`adhoc` profiles. |
| `-o, --output <path>` | — | File path to save the generated `.mobileprovision` / `.provisionprofile`. |

```bash
appitool apple profiles create -b com.example.app -t adhoc -o ./AdHoc_com.example.app.mobileprovision
```

### `appitool apple profiles delete`

Deletes a single provisioning profile by name, UUID, or Portal ID.

| Option | Description |
|:---|:---|
| `-n, --name <name>` | Provisioning profile name. |
| `--uuid <uuid>` | Provisioning profile UUID. |
| `--portal-id <id>` | Provisioning profile Portal ID. |

### `appitool apple profiles prune`

Deletes all `INVALID` (and optionally expired) provisioning profiles from Apple Developer Portal.

| Flag | Default | Description |
|:---|:---|:---|
| `--dry-run` | `false` | Preview candidate profiles without deleting them. |
| `--include-expired` | `false` | Also prune expired profiles in addition to `INVALID` profiles. |

```bash
appitool apple profiles prune --include-expired --dry-run
```

---

## Signing Certificates

### `appitool apple certificates list`

Lists certificates registered on Apple Developer Portal with status (`ACTIVE` / `EXPIRED`), type, serial number, and expiration date.

| Option | Description |
|:---|:---|
| `-t, --type <filter>` | Filter by certificate type (`distribution`, `development`, `developer-id`, `ios-distribution`, `ios-development`, `mac-distribution`, `mac-development`). |
| `-l, --limit <count>` | Maximum number of items to return. |

### `appitool apple certificates create`

Generates an RSA 2048-bit private key and CSR locally, submits it to Apple Developer Portal, and saves the `.cer` and private `.key` (plus optional `.p12` and Keychain import).

> [!WARNING]
> Keep the generated private key safe—Apple does not store private keys and they cannot be re-downloaded.

| Option / Flag | Default | Description |
|:---|:---|:---|
| `-t, --type <type>` | `distribution` | Certificate type: `development`, `distribution`, `developer-id`, `ios-development`, `ios-distribution`, `mac-development`, `mac-distribution`, `mac-installer`. |
| `-n, --name <cn>` | Auto-generated | Common Name (CN) for the CSR subject. |
| `-o, --output <dir>` | `~/.appitool/certs/{type}/` | Output directory for `.cer`, `.key`, and `.p12`. |
| `--p12` | `false` | Export a `.p12` (PKCS#12) archive containing certificate and private key. |
| `--p12-password <pass>` | `appitool` | Password for the exported `.p12` archive. |
| `--save-to-keychain` | `false` | Import certificate and private key into the `appitool` Keychain and delete `.p12` once verified. |

```bash
appitool apple certificates create -t distribution --p12 --save-to-keychain
```

### `appitool apple certificates delete`

Revokes/deletes a certificate from Apple Developer Portal by Portal ID, name, or serial number.

| Option | Description |
|:---|:---|
| `--portal-id <id>` | Certificate Portal ID. |
| `-n, --name <name>` | Certificate name. |
| `--serial-number <serial>` | Certificate serial number. |

### `appitool apple certificates prune`

Deletes/revokes all expired certificates from Apple Developer Portal.

| Option / Flag | Default | Description |
|:---|:---|:---|
| `--dry-run` | `false` | Preview expired certificates without revoking them. |
| `-t, --type <type>` | — | Filter pruning by certificate type (e.g. `distribution`, `development`). |

---

## Devices

### `appitool apple devices list`

Lists registered devices on Apple Developer Portal.

| Option | Description |
|:---|:---|
| `-p, --platform <platform>` | Filter by platform (`ios`, `macos`, `universal`). |
| `--status <status>` | Filter by status (`enabled`, `disabled`). |
| `-n, --name <query>` | Case-insensitive substring filter on device name. |
| `-l, --limit <count>` | Maximum number of items to return. |

### `appitool apple devices create`

Registers a new test device on Apple Developer Portal.

| Option | Default | Description |
|:---|:---|:---|
| `-n, --name <name>` | **Required** | Device display name (e.g. `"QA iPhone 16"`). |
| `--udid <udid>` | **Required** | Device Unique Device Identifier (UDID). |
| `-p, --platform <platform>` | `ios` | Platform: `ios`, `macos`, `universal`. |

```bash
appitool apple devices create -n "QA iPhone" --udid 00008130-001234567890001E
```

### `appitool apple devices disable`

Disables a registered device by UDID on Apple Developer Portal so it is excluded from new provisioning profiles.

| Option | Description |
|:---|:---|
| `--udid <udid>` | Device UDID to disable (**Required**). |

```bash
appitool apple devices disable --udid 00008130-001234567890001E
```

---

## Users & Invitations

> [!NOTE]
> Managing App Store Connect team users and invitations requires an API key with the **Admin** role. The `ACCOUNT_HOLDER` role cannot be assigned or modified via the API.
>
> **Supported Role Keys (comma-separated):** `admin`, `app-manager`, `developer`, `finance`, `sales`, `marketing`, `customer-support` (alias: `support`), `access-to-reports` (alias: `reports`), `create-apps`, `cloud-managed-developer-id`, `cloud-managed-app-distribution`, `generate-individual-keys`.

### `appitool apple users list`

Lists active team users in App Store Connect.

| Option | Description |
|:---|:---|
| `--username <email>` | Filter by username (Apple ID email). |
| `-r, --roles <roles>` | Filter by comma-separated roles (e.g. `admin,developer`). |
| `-l, --limit <count>` | Maximum number of items to return (omit to fetch all). |

```bash
appitool apple users list
appitool apple users list -r admin,developer
```

### `appitool apple users invite`

Sends an email invitation to add a new user to your App Store Connect team.

| Option / Flag | Default | Description |
|:---|:---|:---|
| `-e, --email <email>` | **Required** | Invitee email address. |
| `--first-name <name>` | **Required** | Invitee first name. |
| `--last-name <name>` | **Required** | Invitee last name. |
| `-r, --roles <roles>` | **Required** | Comma-separated roles to assign (e.g. `developer,app-manager`). |
| `--visible-apps <apps>` | — | Comma-separated App Store Connect App IDs or bundle IDs to grant access. |
| `--all-apps-visible` / `--no-all-apps-visible` | `true` (or `false` if `--visible-apps` is set) | Grant visibility to all apps. |
| `--provisioning-allowed` / `--no-provisioning-allowed` | Role default | Allow access to certificates, identifiers, and profiles. |

```bash
appitool apple users invite \
  -e dev@example.com \
  --first-name Jane \
  --last-name Doe \
  -r developer \
  --visible-apps com.example.app \
  --provisioning-allowed
```

### `appitool apple users update`

Updates an active team user's roles, app visibility, or provisioning access (identify user with `--id` or `--username`).

| Option / Flag | Description |
|:---|:---|
| `--id <id>` | User resource ID in App Store Connect. |
| `--username <email>` | User username (Apple ID email). |
| `-r, --roles <roles>` | Comma-separated roles to assign. |
| `--visible-apps <apps>` | Comma-separated App Store Connect App IDs or bundle IDs for visible apps. |
| `--all-apps-visible` / `--no-all-apps-visible` | Grant or restrict visibility to all apps. |
| `--provisioning-allowed` / `--no-provisioning-allowed` | Allow or disallow access to certificates, identifiers, and profiles. |

```bash
appitool apple users update --username dev@example.com -r app-manager --all-apps-visible
```

### `appitool apple users delete`

Removes an active team user from App Store Connect (identify user with `--id` or `--username`).

| Option | Description |
|:---|:---|
| `--id <id>` | User resource ID to remove. |
| `--username <email>` | User username (Apple ID email) to remove. |

```bash
appitool apple users delete --username dev@example.com
```

### `appitool apple invitations list`

Lists pending team user invitations in App Store Connect.

| Option | Description |
|:---|:---|
| `-e, --email <email>` | Filter by invitee email address. |
| `-r, --roles <roles>` | Filter by comma-separated roles. |
| `-l, --limit <count>` | Maximum number of items to return (omit to fetch all). |

```bash
appitool apple invitations list
```

### `appitool apple invitations cancel`

Cancels a pending user invitation in App Store Connect (identify invitation with `--id` or `-e, --email`).

| Option | Description |
|:---|:---|
| `--id <id>` | Invitation resource ID to cancel. |
| `-e, --email <email>` | Invitee email address whose pending invitation should be canceled. |

```bash
appitool apple invitations cancel -e dev@example.com
```

---

## Assets (`appitool apple assets`)

Manages the App Store product page images of a version, per localization:

| Kind | `-t, --type` values | API |
|:---|:---|:---|
| Screenshots | screenshot device slots (`iphone-67`, `ipad-pro-129`, `iphone-duo`, … — see `assets types`) | `APP_SCREENSHOT` / `IMESSAGE_APP_SCREENSHOT` placements with the slot's placement group (e.g. `IPHONE_DYNAMIC_ISLAND_LARGE_PROFILE`) |
| Product page header (iOS 27+) | `header` | `PRODUCT_PAGE_HEADER_ASSET` placement |
| Search results (iOS 27+) | `search` | `APP_STORE_SEARCH_RESULTS_ASSET` placement |

All types use the App Store Connect **Asset Library** (API 4.6.1): an image is uploaded into the app's Asset Library (reserve → chunked upload → commit, then processing) and then *placed* on a version localization. Removing a placement keeps the image in the Asset Library. Screenshot slots hold up to 10 images in display order (reordered with placement ordering requests); `header` / `search` hold exactly one image, and placing a new one replaces the current one. Screenshots need an editable version; header/search can also be changed on a live version. Videos are not supported yet.

Everything lives in one local tree: `~/.appitool/assets/<project>/apple/<locale>/<type>/`, where `<type>` is a screenshot slot key (up to 10 images) or `header` / `search` (exactly one image). When [`STORE_ASSETS_PATH`](/guide/configuration#store-assets-apple-assets-google-assets) is set, the tree is `<STORE_ASSETS_PATH>/apple/<locale>/<type>/` instead (default paths below then refer to that folder).

All `assets` subcommands (except `types` and `specs`) accept shared app-resolution options:

| Option | Default / `.env` Fallback | Description |
|:---|:---|:---|
| `-b, --bundle-id <id>` | `APPLE_BUNDLE_ID`, else the Xcode project, else the Expo config | Target application bundle identifier |
| `--app-id <id>` | — | Numeric App Store Connect App ID (takes precedence over `--bundle-id`) |
| `-p, --platform <platform>` | `ios` | Target platform (`ios`, `macos`, `tvos`, `visionos`) |
| `--app-version <ver>` | Auto-selects editable version (or latest for `list`) | Explicit App Store version string (e.g. `1.2.0`) |

#### Custom product pages

`list`, `upload`, `download`, and `delete` work on a [custom product page](#product-pages-appitool-apple-product-pages) instead of the app version with `--product-page <id|name>`:

- **Images:** iPhone and iPad screenshots (up to 10 per slot), one `header`, and one `search` image per localization. Mac, TV, Watch, Vision Pro, and iMessage folders are refused before anything is changed.
- **Version:** `upload` and `delete` need an editable page version; otherwise they change nothing and name the command to run. `list` and `download` read the newest version, or the one given with `--page-version <number>`.
- **Localizations:** missing ones are added to the page, but only those the app already has (see [`apple locales create`](#appitool-apple-locales-create)).
- **Default folder:** `~/.appitool/assets/<project>/apple-product-pages/<page id>/<locale>/<type>/` (`<STORE_ASSETS_PATH>/apple-product-pages/<page id>/…` when set). `product-pages create`, `check`, and `list --versions` print it.
- **Not combinable** with `--app-version`, a `--platform` other than `ios`, or `--all-locales`.

```bash
appitool apple assets upload --product-page "Winter" --replace --prune --dry-run
appitool apple assets list --product-page "Winter" --page-version 1
```

### `appitool apple assets list`

Lists screenshots per device slot (in display order) and header / search results placements on the resolved App Store version, with placement IDs, dimensions, and states. Screenshots in device slots appitool does not know yet are reported with their placement group.

| Option | Description |
|:---|:---|
| `--locale <locale>` | Filter by App Store locale (e.g. `en-US`, `tr`). Omit to list all localizations. |
| `-t, --type <type>` | Filter by screenshot slot (e.g. `iphone-67`, `ipad-pro-129`, `iphone-duo`), `header`, or `search`. |
| `--product-page <id\|name>` / `--page-version <number>` | Read a [custom product page](#custom-product-pages) (default: its newest version). |
| `--asset-library` | Instead of the regular view, list every Asset Library placement on each localization (all placement types, including screenshot placements, with their placement group). |

```bash
appitool apple assets list -b com.example.app
appitool apple assets list -b com.example.app --app-version 1.2.0 --locale en-US -t iphone-67
```

### `appitool apple assets upload`

Uploads screenshots (to an editable App Store version, e.g. `PREPARE_FOR_SUBMISSION`; new screenshots are added at the end of their slot, and slots that would exceed 10 images are rejected before any change) and header / search results images either from explicit flat image paths (`--locale` and `-t` required) or symmetrically from a `<locale>/<type>/` directory tree defaulting to `~/.appitool/assets/<project>/apple/` (`--locale` and `-t` optional filters). If a target locale does not exist yet on the editable App Store version, it is automatically created (along with its editable app info localization using `<locale>/metadata/name.txt` or an existing app name) before uploading. Each `header` / `search` folder must contain exactly one image; it replaces that localization's current placement (a new placement is created first and the old one removed; if App Store Connect rejects a second placement, the old one is removed first). A file used for several localizations is uploaded to the Asset Library once.

| Option / Flag / Argument | Default | Description |
|:---|:---|:---|
| `--locale <locale>` | — | App Store localization locale (e.g. `en-US`, `tr`). Required for flat files; optional filter for `<locale>/<type>/` trees. |
| `-t, --type <type>` | — | Screenshot slot (e.g. `iphone-67`, `ipad-pro-129`, `APP_IPHONE_67`, `iphone-duo`), `header`, or `search`. Required for flat files; optional filter for directory trees. |
| `--replace` | `false` | Remove the existing screenshots of each target slot before uploading. For `<locale>/<type>/` trees, also writes each folder's sync manifest. Header/search slots are always replaced. |
| `--product-page <id\|name>` | — | Upload to a [custom product page](#custom-product-pages) instead of the app version. |
| `--prune` | `false` | After all uploads succeeded, remove the page's screenshots whose `<locale>/<type>/` folder is missing or empty. Header/search images and localizations are kept, and so are types appitool does not know (with a warning). Requires `--product-page`, `--replace`, and a directory tree; cannot be combined with `--locale` or `--type`. Without it, such screenshots are only listed in a warning. |
| `--sync` | `false` | Mirror `<locale>/<type>/` folders using `.appitool-manifest.json` (see [Asset sync](#asset-sync)). Cannot be combined with `--replace`; requires a directory tree, not explicit files or a flat folder. |
| `--all-locales` | `false` | Place one explicit `header` or `search` file on every localization of the version (requires a file and `-t header` / `-t search`; cannot be combined with `--locale` or `--sync`). |
| `--wait-processing` / `--no-wait-processing` | `true` (`--wait-processing`) | Wait for App Store Connect to process each uploaded image. |
| `--dry-run` | `false` | Validate files and preview upload targets without contacting App Store Connect. With `--sync`, reads App Store Connect (no changes) and prints the sync plan. With `--product-page`, also reads App Store Connect, shows what would be added, replaced, and pruned, and fails where the real upload would (unknown page, no editable version). |
| `-f, --file <path>` | `$STORE_ASSETS_PATH/apple/` or `~/.appitool/assets/<project>/apple/` | PNG/JPEG file, flat directory, or `<locale>/<type>/` directory tree. Repeatable. |

```bash
# Bulk-upload all locales and types from ~/.appitool/assets/<bundle-id>/apple/
appitool apple assets upload --replace

# Bulk-upload only en-US slots from the default per-project directory
appitool apple assets upload --locale en-US --replace

# Upload flat directory images for a single locale and display type
appitool apple assets upload \
  -b com.example.app \
  --locale en-US \
  -t iphone-67 \
  --replace \
  -f ./screenshots/ios/en-US/iphone-67/

# Preview, then apply, only the local changes since the last download/sync
appitool apple assets upload --sync --dry-run
appitool apple assets upload --sync

# Use one header image for every localization
appitool apple assets upload --all-locales -t header -f ./header.png

# Set the en-US search results image
appitool apple assets upload --locale en-US -t search -f ./search.png
```

#### Asset sync

`download`, `upload --replace` (directory trees), and `upload --sync` write a `.appitool-manifest.json` into each `<locale>/<type>/` folder. For screenshot folders it records the slot identity (`<version-id>/<locale>/<placement-group>`) and, for every file, the matching placement ID and the SHA-256 of the local file. For `header` / `search` folders it records the placed Asset Library image ID and the file's SHA-256.

`header` / `search` folders under `--sync`: unchanged file whose image is still placed → nothing is sent; changed file (or a different image placed) → upload and place; no manifest and nothing placed → upload and place; no manifest but an image is placed → error (run `download` first, or upload without `--sync` to replace it). Header/search slots are planned before any screenshot change.

Screenshot folders:

`upload --sync` plans every slot before changing anything; any planning error aborts the run without remote changes. Per slot:

| Local state | Action |
|:---|:---|
| File in manifest, checksum unchanged | Keep (no upload). |
| File in manifest, checksum changed | Replace: upload and place the new file, then remove the old placement (removes first when the slot already has 10 screenshots). |
| File renamed but content unchanged | Keep (matched by checksum). |
| File not in manifest | Add. |
| Manifest entry whose file was removed | Remove the placement from App Store Connect. |
| Screenshot on App Store Connect not in the manifest | Left untouched (warning) and placed after the managed screenshots. |

After uploads, the slot order is set to the local file-name order (`01_…`, `02_…`) with a placement ordering request, and the manifest is rewritten.

| Manifest | Remote slot | Result |
|:---|:---|:---|
| Missing | Empty | Bootstrap: upload all files in file-name order, write the manifest. |
| Missing | Has screenshots | Error: run `download` first or use `--replace`. |
| For a different slot or version | — | Error: run `download` again or delete the manifest and use `--replace`. |

Slots that would exceed App Store Connect's limit of 10 screenshots → error before any change. A `<locale>/<type>/` folder with no images is skipped, so emptying a folder does not clear its slot; use `apple assets delete` for that.

### `appitool apple assets download`

Downloads screenshots from App Store Connect (`imageAsset.templateUrl` at full resolution) into `<output>/<locale>/<type>/01_<name>.<ext>`, and placed header / search results images into `<output>/<locale>/<header|search>/<name>.<ext>`. By default, files are stored per project under `~/.appitool/assets/<bundle-or-app-id>/apple/`. Existing leading order prefixes (`01_...`) are stripped before applying the current store order prefix so round-tripping download → upload → download does not double-prefix filenames.

Downloaded files are the images served by Apple's CDN, which can be smaller than the originally uploaded files (same dimensions, different encoding). Each slot folder also gets a `.appitool-manifest.json` for [`upload --sync`](#asset-sync). Screenshots in device slots appitool does not know yet are skipped with a warning. Images written by a previous download whose screenshots no longer exist on App Store Connect are removed; other local images are kept and reported (`upload --sync` would add them).

| Option / Flag | Default | Description |
|:---|:---|:---|
| `--locale <locale>` | — | Filter by App Store locale (e.g. `en-US`, `tr`). Omit to download all locales. |
| `-t, --type <type>` | — | Filter by screenshot slot (e.g. `iphone-67`, `ipad-pro-129`, `iphone-duo`), `header`, or `search`. |
| `--product-page <id\|name>` / `--page-version <number>` | — | Download from a [custom product page](#custom-product-pages) (default: its newest version). |
| `-o, --output <dir>` | `~/.appitool/assets/<project>/apple/` | Custom destination root directory. |
| `--dry-run` | `false` | Preview target local paths and CDN URLs without downloading files. |

```bash
# Download all locales and display types for the project to ~/.appitool/assets/<bundle-id>/apple/
appitool apple assets download

# Download only en-US iPhone 6.7" screenshots into a custom folder
appitool apple assets download -b com.example.app --locale en-US -t iphone-67 -o ./downloads/ios
```

### `appitool apple assets delete`

Removes one placement by ID, or all assets for `--locale` (and optional `--type`). Removing a placement takes the image off the localization; the image stays in the Asset Library. Screenshots require an editable version; with `-t header` / `-t search` a live version can be used. Guarded in CI mode.

| Option / Flag | Default | Description |
|:---|:---|:---|
| `--id <placement-id>` | — | Placement ID to remove, as shown by `assets list` (mutually exclusive with `--all`). |
| `--locale <locale>` | — | App Store localization locale when deleting with `--all`. |
| `-t, --type <type>` | — | Optional filter when deleting with `--all`: a screenshot slot (e.g. `iphone-67`, `iphone-duo`), `header`, or `search`. Omit to remove all types (screenshots, header, and search). |
| `--product-page <id\|name>` | — | Remove from a [custom product page](#custom-product-pages) with `--all`. |
| `--all` | `false` | Remove all assets matching `--locale` (and optional `--type`). |
| `--dry-run` | `false` | Preview matching assets without removing them. |

```bash
appitool apple assets delete --id "<placement-id>"
appitool apple assets delete -b com.example.app --locale en-US -t iphone-67 --all --dry-run
```

### `appitool apple assets types`

Lists all supported screenshot slots (the 33 App Store Connect screenshot display types plus `iphone-duo` and `imessage-iphone-duo`) with their CLI aliases and Asset Library placement groups, plus `header` and `search` (no credentials required).

```bash
appitool apple assets types
```

### `appitool apple assets specs`

Shows Apple's current image specs live from `appAssetLibraryRefData` (needs only Apple credentials):

- **header / search:** requirement status (optional), whether Apple lists it for custom product pages, size or size range, aspect ratio, formats, maximum file size, alpha, universal assets.
- **screenshot:** one entry per device slot with its `-t` key, display class (e.g. `IPHONE_DYNAMIC_ISLAND_LARGE_DISPLAY`), platform, placement group, requirement status (from Apple's submission guidelines), screen dimensions, maximum count per version and per [custom product page](#product-pages-appitool-apple-product-pages), and the accepted sizes, formats, maximum file size, and alpha rules.

| Option | Description |
|:---|:---|
| `-t, --type <kind>` | `screenshot`, `header`, `search`, or one screenshot slot (e.g. `iphone-67`, `iphone-duo`). Omit to show all. |

```bash
appitool apple assets specs
appitool apple assets specs -t header
```

---

## Product Pages (`appitool apple product-pages`)

Manages [custom product pages](https://developer.apple.com/app-store/custom-product-pages/): extra versions of an app's App Store page, each with its own link, screenshots, promotional text, and optional deep link. Their images are managed with [`apple assets --product-page`](#custom-product-pages), and their promotional text with [`apple metadata upload --product-page`](#product-page-text). They exist for iPhone and iPad only, so there is no `--platform`. Submitting a page for review stays in App Store Connect.

App Store Connect edits a page through **versions**: an approved version can't be changed, so the next change needs a new version. Apple assigns the version numbers. The newest version decides the page's status:

| Status | Newest version | `create` |
|:---|:---|:---|
| `missing` | No page with that name | Creates the page with its first version |
| `editable` | `PREPARE_FOR_SUBMISSION`, `REJECTED` | Fails: there is already a version to edit |
| `approved` | `APPROVED`, `REPLACED_WITH_NEW_VERSION`, or the page has no version | Creates the next version |
| `locked` | Any other state (`READY_FOR_REVIEW`, `WAITING_FOR_REVIEW`, `IN_REVIEW`, `ACCEPTED`) | Fails: remove it from the submission, wait, or cancel the review, in App Store Connect |

`list`, `check`, and `create` take `-b, --bundle-id <id>` (default `APPLE_BUNDLE_ID` / Xcode project) or `--app-id <id>`.

**Name or ID:** `check` and `create` take `-n, --name <name>` (exact) or `--product-page <id>`, not both; without either, the name is `Appitool`. An unknown ID is an error, never `missing`. Two pages with the same name are an error that lists their IDs. Scripts should store the ID, because a page can be renamed.

### `appitool apple product-pages list`

Lists the pages with their ID, status, link, visibility, and newest version.

| Option / Flag | Default | Description |
|:---|:---|:---|
| `--product-page <id\|name>` | all pages | Show only one page. |
| `--versions` | `false` | Show all versions of each page, newest first, and its local folder. |
| `--json` | `false` | Print [JSON](#product-pages-json): an array with one object per page. |

### `appitool apple product-pages check`

Shows a page's status and changes nothing. The exit code is `0` for every status; with `--status` it is `1` when the status differs.

| Option / Flag | Default | Description |
|:---|:---|:---|
| `-n, --name <name>` / `--product-page <id>` | `Appitool` | Page to check. |
| `--status <status>` | — | Expected status: `missing`, `editable`, `approved`, or `locked`. |
| `--json` | `false` | Print [JSON](#product-pages-json). |

```bash
# Make sure there is a version to edit. `||`, not a pipe: create runs only when the check doesn't match.
appitool apple product-pages check -n "Winter" --status editable || appitool apple product-pages create -n "Winter"
```

### `appitool apple product-pages create`

Creates a page with its first version and the app's primary language, or the next version of a page whose status is `approved`. It creates something or fails; it never does nothing. After creating a next version, it warns about languages that lost their promotional text, and about a lost deep link.

| Option / Flag | Default | Description |
|:---|:---|:---|
| `-n, --name <name>` / `--product-page <id>` | `Appitool` | Page to create (at most 100 characters), or to create the next version of. |
| `--deep-link <url>` | — | Deep link the page opens in the app (e.g. `myapp://winter`; App Store Connect refuses a bare `myapp://`). |
| `--dry-run` | `false` | Show what would be created. Can't be combined with `--json`. |
| `--json` | `false` | Print [JSON](#product-pages-json), e.g. to store the page's ID. |

### `appitool apple product-pages update`

| Option / Flag | Default | Description |
|:---|:---|:---|
| `--id <id>` | *(Required)* | Page to change. |
| `-n, --name <name>` | unchanged | New name (at most 100 characters). |
| `--visible` / `--no-visible` | unchanged | Show or hide the page. |
| `--deep-link <url>` | unchanged | Set or replace the deep link. Needs an `editable` page. |
| `--no-deep-link` | `false` | Remove the deep link. Needs an `editable` page. |
| `--dry-run` | `false` | Show what would change. |

### `appitool apple product-pages delete`

Deletes a page with all its versions. A single version can't be deleted (the API has no such request). Destructive: skipped in CI mode unless `--no-ci` is passed.

| Option / Flag | Default | Description |
|:---|:---|:---|
| `--id <id>` | *(Required)* | Page to delete. |
| `--dry-run` | `false` | Show which page would be deleted. |
| `--ci` / `--no-ci` | auto | CI guard (see [`GlobalCIOptions`](/commands/overview#globalcioptions)). |

```bash
appitool apple product-pages list --versions
appitool apple product-pages create -n "Winter" --deep-link "myapp://winter"
appitool apple product-pages update --id <id> -n "Winter sale" --visible
appitool apple product-pages delete --id <id> --dry-run
```

### `appitool apple product-pages export`

Copies the page's local files (`apple-product-pages/<page id>/`) into one folder for sharing, translating, or backup: `<locale>/<type>/` with the images numbered in upload order and `listing.csv` with the promotional text of every language. It reads App Store Connect and changes nothing there. [`google product-pages export`](/commands/google#product-pages-appitool-google-product-pages) makes the same layout.

| Option / Flag | Default | Description |
|:---|:---|:---|
| `--product-page <id\|name>` | *(Required)* | Page to export. |
| `--locale <code>` | all languages | Export only this language. |
| `-o, --output <dir>` | `./apple-product-page-<id>` | Output folder. It must be new or empty; an export never replaces files. |
| `--dry-run` | `false` | Show what would be exported. |

- Files `assets upload` or `metadata upload` would refuse (image types a page can't have, too many or unreadable images, other text fields, a text over 170 characters) are errors, and nothing is written.
- Without local files, run `appitool apple assets download --product-page <id>` first.

### `appitool apple product-pages import`

Puts the texts of an edited `listing.csv` back into `<locale>/metadata/promotional_text.txt`. Only local files change; send them with [`apple metadata upload --product-page`](#product-page-text).

| Option / Flag | Default | Description |
|:---|:---|:---|
| `--product-page <id\|name>` | *(Required)* | Page to change. |
| `-f, --file <csv>` | *(Required)* | File with the columns `language` and `promotional_text`. |
| `--locale <code>` | all languages | Import only this language. |
| `--dry-run` | `false` | Show which texts would change. |

The [rules for `listing.csv`](/commands/google#listing-csv) are the same for both stores.

```bash
appitool apple product-pages export --product-page "Winter" -o winter
# edit winter/listing.csv in Excel or Numbers, save it as CSV (UTF-8)
appitool apple product-pages import --product-page "Winter" -f winter/listing.csv
appitool apple metadata upload --product-page "Winter"
```

### Product Pages JSON

`check` and `create` print one object, `list` an array of them:

```json
{
  "page": {
    "id": "123",
    "name": "Winter",
    "url": "https://apps.apple.com/...",
    "version": { "deepLink": "myapp://winter", "id": "456", "number": "2", "state": "PREPARE_FOR_SUBMISSION" },
    "visible": true
  },
  "status": "editable"
}
```

- `page` is `null` when the status is `missing`; `state` is Apple's exact value.
- `version` is the newest one. `list --versions` adds `versions` to each page, newest first.
- Empty values are written as `null`, never left out.
- Only the JSON goes to standard output; messages and errors go to standard error.

---

## Metadata (`appitool apple metadata`)

Manages App Store listing text as one plain-text file per field: `<root>/<locale>/metadata/<field>.txt`, where `<root>` is `$STORE_ASSETS_PATH/apple/` or `~/.appitool/assets/<project>/apple/` (the same folder as `apple assets`; image commands ignore `metadata/` folders). There is one current set of files per locale (no per-version folders); git history keeps earlier texts.

| File | Field | Limit | Lives on |
|:---|:---|:---|:---|
| `name.txt` | Name | 30 | App info localization |
| `subtitle.txt` | Subtitle | 30 | App info localization |
| `privacy_policy_url.txt` | Privacy Policy URL | — | App info localization |
| `privacy_choices_url.txt` | Privacy Choices URL | — | App info localization |
| `description.txt` | Description | 4000 | Version localization |
| `keywords.txt` | Keywords (comma-separated) | 100 | Version localization |
| `promotional_text.txt` | Promotional Text | 170 | Version localization |
| `whats_new.txt` | What's New | 4000 | Version localization |
| `marketing_url.txt` | Marketing URL | — | Version localization |
| `support_url.txt` | Support URL | — | Version localization |

**App-level fields** (one value for all languages) live in `<root>/metadata/<field>.txt`:

| File | Field | Lives on | Editable when |
|:---|:---|:---|:---|
| `copyright.txt` | Copyright | Version | Version editable |
| `primary_category.txt`, `primary_subcategory_one.txt`, `primary_subcategory_two.txt`, `secondary_category.txt`, `secondary_subcategory_one.txt`, `secondary_subcategory_two.txt` | Categories (App Store category IDs such as `PRODUCTIVITY`, `GAMES_ACTION`; validated against `appCategories` for the platform; list them with [`apple categories list`](#appitool-apple-categories-list)) | App info | App info editable |
| `review_contact_first_name.txt`, `review_contact_last_name.txt`, `review_contact_phone.txt`, `review_contact_email.txt` | App Review contact | Version (App Review details) | Version editable |
| `review_notes.txt` | App Review notes (max 4000) | Version (App Review details) | Version editable |
| `review_demo_account_required.txt` | `true` / `false` | Version (App Review details) | Version editable |
| `review_demo_account_name.txt` | Demo account user name | Version (App Review details) | Version editable |
| `content_rights_declaration.txt` | `DOES_NOT_USE_THIRD_PARTY_CONTENT` or `USES_THIRD_PARTY_CONTENT` | App | Any time |
| `accessibility_url.txt` | Accessibility URL | App | Any time |

The demo account password is a secret: it is never written to or read from files. Set `APPLE_REVIEW_DEMO_PASSWORD` (e.g. in `.env`) to upload it; it is sent only when it differs from the current value and is masked in all output. App Review details are created when the version has none yet.

**Which version and app info:** the version is resolved like `assets` (editable version preferred, `--app-version` to pick one, otherwise the latest). The app info is the editable one while a new version is being prepared, otherwise the live one. Every command prints the version and app info state it reads from or writes to. Name, subtitle, and privacy changes need an editable app info and go live with the next version; version fields need an editable version, except `promotional_text`, which can also change on a live version.

All subcommands accept the shared app options (`-b, --bundle-id`, `--app-id`, `-p, --platform`, `--app-version`).

### `appitool apple metadata list`

Shows the app-level fields (`[app]`, password masked) and every field per localization with its character count and limit (long texts are shortened).

| Option | Description |
|:---|:---|
| `--locale <locale>` | Show only this locale (app-level fields are skipped). |

### `appitool apple metadata download`

Writes each non-empty field to `<locale>/metadata/<field>.txt` and app-level fields to `metadata/<field>.txt` (with a trailing newline; the demo account password is never written). Existing files are overwritten.

| Option / Flag | Default | Description |
|:---|:---|:---|
| `--locale <locale>` | — | Download only this locale (app-level fields are skipped). |
| `-o, --output <dir>` | `$STORE_ASSETS_PATH/apple/` or `~/.appitool/assets/<project>/apple/` | Metadata root directory. |
| `--dry-run` | `false` | Preview files without writing them. |

### `appitool apple metadata upload`

Reads `<locale>/metadata/*.txt` and `metadata/*.txt`, compares each file with the store value (surrounding whitespace ignored, `\r\n` treated as `\n`), and sends only fields that differ. Missing and empty files are ignored, so a blank file never clears a store field. Everything is planned first: length limits, value checks (categories, content rights, `true`/`false`; changed `privacy_policy_url`, `privacy_choices_url`, `marketing_url`, `support_url`, and `accessibility_url` must be `http(s)` URLs and a changed `review_contact_email` an email address, while unchanged values are not checked), and editability are checked before any change, and any error aborts the run. Local locales that do not exist yet on the editable version or app info are automatically created and populated during upload (using `name.txt` or an existing localization's app name when creating the app info localization).

| Option / Flag / Argument | Default | Description |
|:---|:---|:---|
| `--locale <locale>` | — | Upload only this locale (app-level fields are skipped). |
| `--product-page <id\|name>` | — | Upload the promotional text of a [custom product page](#product-page-text) instead of the app's metadata. |
| `--dry-run` | `false` | Print the per-field changes without sending them. |
| `-f, --file <dir>` | `$STORE_ASSETS_PATH/apple/` or `~/.appitool/assets/<project>/apple/` | Metadata root containing `<locale>/metadata/` folders. |

```bash
appitool apple metadata download
# edit ~/.appitool/assets/<bundle-id>/apple/en-US/metadata/whats_new.txt
appitool apple metadata upload --dry-run
appitool apple metadata upload
```

#### Product page text

A [custom product page](#product-pages-appitool-apple-product-pages) has one text of its own, the promotional text (at most 170 characters). With `--product-page <id|name>`, `upload` reads only `<locale>/metadata/promotional_text.txt`, by default from `~/.appitool/assets/<project>/apple-product-pages/<page id>/` (`<STORE_ASSETS_PATH>/apple-product-pages/<page id>/` when set), and sends the texts that differ.

- The page needs an editable version; otherwise nothing is changed and the command to run is named.
- Any other metadata file with content is an error, before anything is changed.
- A missing localization is added to the page if the app has it.
- Cannot be combined with `--app-version` or a `--platform` other than `ios`. `--dry-run` reads from App Store Connect.

```bash
appitool apple metadata upload --product-page "Winter" --dry-run
appitool apple metadata upload --product-page "Winter"
```

### `appitool apple categories list`

Lists the App Store category IDs for a platform (`GET /v1/appCategories`), each top-level category followed by its subcategory IDs (e.g. `GAMES` → `GAMES_ACTION`). Use these values in the category files of [`apple metadata`](#metadata-appitool-apple-metadata).

| Option | Default | Description |
|:---|:---|:---|
| `-p, --platform <platform>` | `ios` | Target platform (`ios`, `macos`, `tvos`, `visionos`). |

```bash
appitool apple categories list
appitool apple categories list -p macos
```

---

## Locales (`appitool apple locales`)

Lists, adds, and removes App Store Connect localizations on the resolved version and app info. All subcommands accept the shared app options (`-b, --bundle-id`, `--app-id`, `-p, --platform`, `--app-version`).

### `appitool apple locales list`

Lists every localization present on the resolved App Store version and app info, showing each side's localization ID (or `missing`) and localized app name.

```bash
appitool apple locales list -b com.example.app
```

### `appitool apple locales create`

Adds a localization to the editable App Store version (`POST /v1/appStoreVersionLocalizations`) and editable app info (`POST /v1/appInfoLocalizations`). If one side already exists, only the missing side is created.

| Option / Flag | Default | Description |
|:---|:---|:---|
| `--locale <locale>` | **Required** | App Store locale code to add (e.g. `tr`, `de-DE`, `fr-FR`). |
| `-n, --name <name>` | Existing app name | Localized app name for the app info localization (`en-US` or first existing localization's name when omitted). |
| `--dry-run` | `false` | Preview which localizations would be created without modifying App Store Connect. |

```bash
appitool apple locales create --locale tr
appitool apple locales create --locale tr -n "Uygulama" --dry-run
```

### `appitool apple locales delete`

Removes a localization from the editable App Store version (`DELETE /v1/appStoreVersionLocalizations/{id}`) and editable app info (`DELETE /v1/appInfoLocalizations/{id}`). Guarded in CI mode. App Store Connect does not allow deleting the app's primary locale.

| Option / Flag | Default | Description |
|:---|:---|:---|
| `--locale <locale>` | **Required** | App Store locale code to remove (e.g. `tr`, `de-DE`). |
| `--dry-run` | `false` | Preview which localizations would be deleted without deleting them. |

```bash
appitool apple locales delete --locale tr --dry-run
appitool apple locales delete --locale tr
```

### Supported Locale Codes

Sample locale codes (see [Apple's App Store Connect locale reference](https://developer.apple.com/help/app-store-connect/reference/locales) for the full list):

| Code | Language | Code | Language |
|:---|:---|:---|:---|
| `ar-SA` | Arabic | `ja` | Japanese |
| `ca` | Catalan | `ko` | Korean |
| `cs` | Czech | `ms` | Malay |
| `da` | Danish | `nl-NL` | Dutch |
| `de-DE` | German | `no` | Norwegian |
| `el` | Greek | `pl` | Polish |
| `en-AU` | English (Australia) | `pt-BR` | Portuguese (Brazil) |
| `en-CA` | English (Canada) | `pt-PT` | Portuguese (Portugal) |
| `en-GB` | English (U.K.) | `ro` | Romanian |
| `en-US` | English (U.S.) | `ru` | Russian |
| `es-ES` | Spanish (Spain) | `sk` | Slovak |
| `es-MX` | Spanish (Mexico) | `sv` | Swedish |
| `fi` | Finnish | `th` | Thai |
| `fr-CA` | French (Canada) | `tr` | Turkish |
| `fr-FR` | French | `uk` | Ukrainian |
| `he` | Hebrew | `vi` | Vietnamese |
| `hi` | Hindi | `zh-Hans` | Chinese (Simplified) |
| `hr` | Croatian | `zh-Hant` | Chinese (Traditional) |
| `hu` | Hungarian | | |
| `id` | Indonesian | | |
| `it` | Italian | | |
