# `appitool marketing`

Renders store marketing images (App Store / Google Play screenshots with a headline, tags, a phone frame and a footer) as JPEG. Two JSON files describe an image:

- **Layout** (`--layout`): where everything goes: the reference canvas, the header, tags, image and footer slots, font sizes and weights. Reusable across apps and languages.
- **Content** (`--content`): what goes there: output size, texts, screenshots, background, phone frame and laurel images.

Rendering uses appitool's built-in MarketingRenderer library (HarfBuzz text shaping, its own raster engine, PNG/JPEG codecs). It does not use CoreGraphics or CoreText, so macOS and Linux produce the same image from the same fonts. Images can be PNG or JPEG.

## Synopsis

```bash
appitool marketing render --layout <source> --content <path> [options]
appitool marketing schema [-t layout|content]
appitool marketing template [-o <path>]
appitool marketing validate --layout <source>
```

## `appitool marketing render`

Renders one image.

| Option | Default | Description |
|:---|:---|:---|
| `--layout <source>` | — (required) | Layout JSON as a file path, `file://` URL or http(s) URL. |
| `--content <path>` | — (required) | Content JSON file. Relative image paths in it are resolved against its folder (then the current folder). |
| `-o, --output <path>` | `<content name>-<layout name>.jpg` next to the content file | Output JPEG. Missing folders are created. E.g. `promo.json` with `layouts/large-header.json` writes `promo-large-header.jpg`; with `https://…/layouts/7.json`, `promo-7.jpg`. |
| `--font <source>` | System font | TrueType/OpenType font (`.ttf`/`.otf`) as a path or http(s) URL (also `file://`, `data:` URL or base64). Relative paths are resolved against the current folder. See [Fonts](#fonts). |
| `--fallback-font <source>` | System color emoji font | Font for characters the main font lacks (e.g. Arabic, CJK, emoji). Repeat to add more; tried in order. See [Color emoji](#color-emoji). |
| `--text-color <hex>` | Picked per text | `#RRGGBB` or `#RGB` for every text. Without it, each text (header, tags, footer) gets dark gray (`#333333`) or white, whichever reads better over the pixels behind it. See [Text color](#text-color). |
| `--quality <0-1>` | `0.9` | JPEG quality. |
| `--rtl` | Off | Lays out header, footer and tags right-to-left: texts are right-aligned and tags start from the right edge. The text's language is not inspected; use it for Arabic, Hebrew, etc. |

Warnings (truncated text, dropped tags, low contrast, missing glyphs, …) are printed with 🟡 and do not fail the command. Errors (missing keys, invalid values, unreadable images or fonts) exit with a non-zero status.

## `appitool marketing schema`

Prints every layout or content JSON key with its JSON type (`integer`, `number`, `string`, `object`, `array`, `enum`) and its rules (ranges, allowed values, what an empty value means), one line per key. Array items are written as `[]`, e.g. `images[].path`. Use it to write or check JSON files without opening this page; the [Content JSON](#content-json) and [Layout JSON](#layout-json) sections below explain the same keys in more detail.

| Option | Default | Description |
|:---|:---|:---|
| `-t, --type <layout\|content>` | Both | Which JSON to describe. Without it, the layout reference is printed, then the content reference. |

```text
$ appitool marketing schema -t content
Content JSON: what goes on one image. Every key is required, even when empty ("" or []); …

width              integer  100...8000. Output width in pixels.
height             integer  100...8000. Output height in pixels.
header             string   Headline. "" leaves the header slot blank.
images             array    Screenshots; images[i] goes into the layout's images[i] slot. …
images[].path      string   Image source. "" leaves the slot blank (no bezel either).
…
```

## `appitool marketing template`

Prints an empty content JSON with every key present, as a starting point. `width` and `height` are `0`; set them before rendering.

| Option | Default | Description |
|:---|:---|:---|
| `-o, --output <path>` | Print to stdout | Write the template to this file. |

## `appitool marketing validate`

Checks a layout the same way `render` reads it: every key present, known values, frames inside the canvas, `min_size <= max_size`, and so on. The error names the offending key.

| Option | Default | Description |
|:---|:---|:---|
| `--layout <source>` | — (required) | Layout JSON as a file path, `file://` URL or http(s) URL. |

## Examples

```bash
# Start a content file, then render it with an example layout from the docs site
appitool marketing template -o promo.json
appitool marketing render --layout https://appitool.appibara.com/marketing/layouts/large-header.json \
  --content promo.json --font Roboto.ttf -o promo.jpg

# Arabic, right-to-left, with a fallback font for the Arabic letters
appitool marketing render --layout layout.json --content arabic.json --rtl \
  --font Roboto.ttf --fallback-font NotoSansArabic.ttf

# Fonts from URLs, fixed text color
appitool marketing render --layout layout.json --content promo.json \
  --font https://example.com/Inter.ttf --text-color "#FFFFFF"

# Check a layout before using it
appitool marketing validate --layout my-layout.json

# List every content key with its type and rules
appitool marketing schema -t content
```

## Example files

The docs site serves example layouts, content files and assets, so they can be used by URL or downloaded as a starting point:

| File | Description |
|:---|:---|
| [`layouts/large-header.json`](/marketing/layouts/large-header.json) | Large header, tags below it, the screenshot bleeds off the bottom; the footer is drawn over the screenshot. |
| [`layouts/small-header.json`](/marketing/layouts/small-header.json) | Smaller header and tags, the screenshot bleeds off the bottom; the footer is drawn over the screenshot. |
| [`layouts/top-screenshot.json`](/marketing/layouts/top-screenshot.json) | The screenshot bleeds off the top, with the footer and tags below it; the header is drawn over the screenshot. |
| [`examples/two-phones-layout.json`](/marketing/examples/two-phones-layout.json) | Two image slots, phones turned ±6° around their bottom center (use with `examples/two-phones.json`). |
| [`examples/custom-layout.json`](/marketing/examples/custom-layout.json) | Tags above a black-weight header, packed from the leading edge. |
| `examples/*.json` | Content files: `basic`, `basic3`, `bg-image`, `long-text`, `empty`, `arabic-rtl` (render with `--rtl`), `two-phones`. Their image paths are relative to `examples/`. |
| `examples/assets/laurel-leading.png`, `laurel-trailing.png` | Placeholder laurel branches for the `laurel` tag style. Use your own PNGs in a real design. |
| `examples/mist_blue.png` | Example phone frame (bezel). |

`scripts/render-marketing-examples.sh` renders every example content file with every example layout into `.build/marketing-examples/`.

## Content JSON

Every key must be present, even when empty (`""`, `[]`); an empty value leaves its slot blank. Keys are snake_case. `appitool marketing template` prints this structure with `width` and `height` set to `0` (fill them in) and an empty `bg_color`:

```json
{
  "width": 1290,
  "height": 2796,
  "header": "",
  "images": [],
  "footer": "",
  "tags": [],
  "bg_color": "#EEF3E2",
  "bg_image": {
    "path": "",
    "position": "top left",
    "offset_x": 0,
    "offset_y": 0,
    "opacity": 1
  },
  "bezel": {
    "path": ""
  },
  "laurel": {
    "leading": "",
    "trailing": ""
  }
}
```

A filled `images` list (each item goes into the layout's image slot with the same index):

```json
"images": [
  { "path": "shot1.png", "offset_x": 0, "offset_y": 0, "opacity": 1 },
  { "path": "shot2.png", "offset_x": -40, "offset_y": 60, "opacity": 0.85 }
]
```

A filled `tags` list:

```json
"tags": [
  { "text": "Apple Design Award", "style": "laurel", "max_lines": 2 },
  { "text": "4.5 ★★★★★", "style": "plain", "max_lines": 1 },
  { "text": "Editors' Choice", "style": "", "max_lines": 0 }
],
"laurel": {
  "leading": "assets/laurel-leading.png",
  "trailing": "assets/laurel-trailing.png"
}
```

| Key | Description |
|:---|:---|
| `width`, `height` | Output size in pixels, 100–8000. |
| `header`, `footer` | Text. Lines and area come from the layout (`max_lines`, `frame`). The font shrinks first; if the text still doesn't fit it is cut with "…" and a warning is printed. |
| `images` | Screenshots. `images[i]` goes into the layout's `images[i]` slot. Images beyond the layout's slots are not drawn (warning); slots without an image stay empty. Later images are drawn over earlier ones. |
| `images[].path` | PNG or JPEG: http(s) URL, file path (relative to the content file's folder), `file://` URL, `data:` URL or base64. Empty leaves the slot blank (no frame either). An embedded color profile (e.g. Display P3) is converted to sRGB; see [Color profiles](#color-profiles). |
| `images[].offset_x`, `offset_y` | Shift from the layout's position, in output pixels. Positive `offset_x` moves right, positive `offset_y` moves down. With a bezel, the whole phone moves. |
| `images[].opacity` | 0–1. The image blends with what is behind it. With a bezel, screenshot and frame fade together as one piece. |
| `tags` | Tag objects. As many as fit are drawn on one row; a warning names how many were dropped. |
| `tags[].text` | Tag text. `\n` forces a line break. Empty or whitespace-only tags are skipped. |
| `tags[].style` | `laurel` (text centered between two laurel branches), `plain` (text only) or `""` (the layout's default). |
| `tags[].max_lines` | Maximum lines inside the tag. The text is split into balanced lines so the tag stays as narrow as possible, never inside a word. `0` uses the layout's default. |
| `laurel.leading`, `laurel.trailing` | Left and right laurel branch PNGs (with alpha); same sources as `images[].path`. Scaled to the tag slot's height and tinted with the tags' text color (only the alpha channel is used). Both are required when any tag uses the `laurel` style. |
| `bg_color` | `#RRGGBB` or `#RGB`; empty means white. Always drawn first. |
| `bg_image.path` | Background image; same sources as `images[].path`. Empty means none. |
| `bg_image.position` | Anchor: `top left`, `top center`, `top right`, `center left`, `center`, `center right`, `bottom left`, `bottom center`, `bottom right`. That point of the image sits on the same point of the canvas. Empty means `top left`. |
| `bg_image.offset_x`, `offset_y` | Shift in output pixels; positive `offset_x` moves right and positive `offset_y` moves down, whatever the `position`. May be negative or fractional. |
| `bg_image.opacity` | 0–1. The image blends with `bg_color` behind it: `0` shows only `bg_color`, `1` the opaque image. |
| `bezel.path` | Phone frame PNG (with alpha); same sources as `images[].path`. Empty means no frame. |

A background image at least as large as the canvas is drawn at its own pixel size and cropped, never scaled down. A smaller one (in either dimension) is scaled up, keeping its aspect ratio, just enough to cover the canvas, then placed and cropped the same way. Where an offset uncovers the canvas, `bg_color` shows. Draw order: `bg_color`, `bg_image`, each image in list order (with its bezel), then header, tags and footer.

Images may have at most 268 megapixels (16384 × 16384). The size is read from the file header, so a larger image is rejected before its pixels are decoded.

### Bezel (phone frame)

The screen area is found from the PNG's alpha channel: the transparent region around the image center, enclosed by the frame (rounded corners included). No extra settings; if there is no enclosed transparent area at the center, rendering fails.

- The frame is scaled so its screen area is exactly as wide as the layout's image slot, and the screen area's center sits on the slot's center. The phone's position depends on the screen area's aspect ratio, not on the screenshot.
- The screenshot keeps its aspect ratio and is scaled from the center just enough to cover the screen area; whatever falls outside it (under the frame too) is clipped.
- There is one `bezel`, applied to every image. A slot whose image `path` is empty gets no frame either.
- The frame is drawn scaled up, so use a PNG at least as wide as the phone in the output (e.g. 1200 px) for sharp edges.

### Tags and laurels

- If a tag's text doesn't fit the tag slot's height (e.g. several lines), the font shrinks for that tag.
- Laurel branches are drawn at the slot's height, keeping their aspect ratio; a tag is as wide as branch + text + branch.
- With the `space_between` distribution, the first and last tags touch the slot's edges and the gaps between tags are equal.

## Layout JSON

The easiest start is copying one of the [example layouts](#example-files). All values are pixels on the `canvas` (values from Figma can be used as they are). When the output size differs, x and widths scale with the output width, y and heights with the output height; font sizes, gaps and the image width scale with the smaller of the two factors.

| Key | Description |
|:---|:---|
| `version` | Currently `1`. |
| `canvas` | Reference canvas: `width`, `height`. |
| `header`, `footer` | `frame` (`x`, `y`, `width`, `height`), `font` (`max_size`, `min_size`, `weight`), `line_height` (multiple of the font size), `max_lines`. |
| `tags` | `frame`, `font` (`size`, `weight`), `style` (`laurel` or `plain`, the tags' default), `max_lines` (default lines per tag, at least 1), `min_gap`, `distribution`: `space_between` (edge to edge, equal gaps) or `leading` (packed from the start with `min_gap` between tags). |
| `images` | Image slots (may be empty). Each has `width`, `anchor`, `x`, `y`, `rotation`. The image's `anchor` point is placed at (`x`, `y`); `anchor` takes the same nine values as `bg_image.position`. Horizontally `left` puts the left edge, `center` the middle and `right` the right edge at `x`; vertically `top` puts the top edge at `y` (the image bleeds off the bottom), `center` the middle and `bottom` the bottom edge (it bleeds off the top). The height follows the image's aspect ratio, and the image may run past any canvas edge. With a bezel, the slot is the frame's screen area. The content's `offset_x` / `offset_y` are added to this position. `x` must be within the canvas width and `y` within its height. |
| `images[].rotation` | `anchor` and `degree`. The screenshot and bezel turn together as one device by `degree` around their `anchor` point. `degree` is a whole number from -360 to 360: positive turns clockwise, negative counter-clockwise, `0` not at all. `anchor` takes the same nine values, relative to the device's bounds (the bezel's outer edges, or the screenshot without a bezel). Position and offsets apply first, then the rotation. |

`weight`: `regular`, `medium`, `semibold`, `bold`, `heavy`, `black`.

Every key is required. Layouts are validated when read: a missing key, an unknown value, a frame outside the canvas or `min_size > max_size` fails with a message naming the key.

## Fonts

A font is a TrueType (`.ttf`) or OpenType (`.otf`) file; no font is built into appitool. Without `--font`, the system's default sans-serif font is used, the first one found of:

| System | Font | Path |
|:---|:---|:---|
| macOS | San Francisco (variable: `wght` + `opsz`) | `/System/Library/Fonts/SFNS.ttf` |
| Fedora (`google-noto-sans-vf-fonts`) | Noto Sans (variable) | `/usr/share/fonts/google-noto-vf/NotoSans[wght].ttf` |
| Debian / Ubuntu (`fonts-dejavu-core`) | DejaVu Sans (static) | `/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf` |
| Alpine (`font-dejavu`) | DejaVu Sans (static) | `/usr/share/fonts/dejavu/DejaVuSans.ttf` |
| Arch (`ttf-dejavu`, not verified) | DejaVu Sans (static) | `/usr/share/fonts/TTF/DejaVuSans.ttf` |

The Linux paths are each distribution's fontconfig `sans-serif` default. If none exists (servers and Docker images usually have no fonts), rendering fails until you pass `--font`. Results depend on the machine without `--font` (line breaks can differ between fonts), so pass a font for the same output everywhere. The SF Pro license only covers mockups of Apple platform interfaces.

- **Variable fonts** (e.g. `Roboto[wdth,wght].ttf`): the layout's weights are applied on the `wght` axis (`regular` 400, `medium` 500, `semibold` 600, `bold` 700, `heavy` 800, `black` 900; clamped to the font's range). A font with an `opsz` (optical size) axis follows the text size.
- **Static fonts** (e.g. `Inter-Bold.ttf`): every text uses the font's own weight. If the layout uses several weights, a warning says they were not applied.
- **Fallback fonts** (`--fallback-font`): characters the main font lacks (e.g. Arabic, Japanese, ★) are looked up in the fallbacks in order. Characters no font has are drawn as the font's missing-glyph box, with a warning naming the field. Roboto has no Arabic, for example; pass an Arabic font (e.g. Noto Sans Arabic) for Arabic text.
- Text is shaped with HarfBuzz: Arabic joining, ligatures and kerning apply. Mixed right-to-left and left-to-right text is ordered with a simplified bidi algorithm.
- `.ttc` collections use their first face.

## Color emoji

Without `--fallback-font`, the system's color emoji font is the fallback, the first one found of:

| System | Path |
|:---|:---|
| macOS | `/System/Library/Fonts/Apple Color Emoji.ttc` |
| Debian / Ubuntu (`fonts-noto-color-emoji`) | `/usr/share/fonts/truetype/noto/NotoColorEmoji.ttf` |
| Fedora (`google-noto-color-emoji-fonts`) | `/usr/share/fonts/google-noto-color-emoji-fonts/Noto-COLRv1.ttf` (older releases: `NotoColorEmoji.ttf`) |
| Alpine (`font-noto-emoji`), Arch (`noto-fonts-emoji`) | `/usr/share/fonts/noto/NotoColorEmoji.ttf` |

If none exists, rendering continues without it: emoji are drawn as missing-glyph boxes with a warning. The system font and emoji font are memory-mapped once (Apple Color Emoji is about 190 MB).

Passing `--fallback-font` at least once replaces the system emoji font, so add an emoji font to the fallbacks if you need emoji. Emoji look different per machine without it (Apple on macOS, Noto on Linux); for the same result everywhere pass one explicitly, e.g. [Noto Color Emoji](https://github.com/googlefonts/noto-emoji) (OFL, redistributable):

```bash
--font Roboto.ttf --fallback-font NotoColorEmoji.ttf
```

- Supported formats: COLRv0, COLRv1 (vector, with gradients), CBDT (Google bitmaps) and sbix (Apple bitmaps, e.g. `Apple Color Emoji.ttc`). SVG-only emoji fonts (OpenType `SVG ` table) are not supported; their emoji are drawn with the font's plain glyphs, if any.
- Emoji keep their own colors; the text color is not applied. Parts of a COLR glyph that use the foreground color get the text color.
- Sequences are one character: ZWJ sequences (👨‍👩‍👧), skin tones (👋🏽), flags (🇹🇷), keycaps (1️⃣) and characters with `U+FE0F` (❤️), which are looked up in color fonts first; characters with `U+FE0E` are looked up in plain fonts first.
- Spaces after an emoji come from the text font (an emoji font's space is as wide as an emoji).
- Emoji size and width follow the emoji font's design: Noto is about 25% wider than Apple's.

## Color profiles

Output is sRGB. Images with an embedded color profile (PNG `iCCP` or JPEG `APP2 ICC_PROFILE`), whether screenshots, backgrounds, bezels or laurels, are converted to sRGB when read. iPhone and Mac screenshots are usually Display P3 and look washed out without the conversion.

- Supported: RGB matrix/tone-curve profiles (Display P3, Adobe RGB, ProPhoto/ROMM, Generic RGB, most display profiles). Results match littleCMS (within 1/255).
- The conversion is relative colorimetric: very saturated colors outside sRGB are clipped to its edge (macOS does the same by default).
- Images without a profile or with an sRGB profile are left unchanged.
- Unsupported profiles (LUT-based, gray, CMYK) and PNG `cHRM`/`gAMA` chunks are ignored; the image is taken as sRGB.
- For Rec. 709 / Rec. 2020 (video) profiles macOS ColorSync applies a non-standard conversion; appitool follows the ICC standard and littleCMS instead. Screenshots practically never use these profiles.

## Text color

Without `--text-color`, each text (header, tags, footer) gets its own color: the pixels right behind it (background color, background image and screenshots together) are read, and dark gray (`#333333`) or white is picked, whichever has the higher contrast over the worst 5% of them. On a plain background this matches picking by the background color. If neither reaches a contrast of 3.0 (the WCAG large-text threshold), a low-contrast warning is printed.

## WebAssembly

The renderer also ships as a WebAssembly module with a JavaScript API, for browsers and Node.js: every [GitHub release](https://github.com/appibara-ltd/appitool/releases) has `appitool-marketing-wasm.tar.gz` (about 3 MB; the module is about 10 MB uncompressed). It unpacks to an `appitool-marketing` folder with the `.wasm` file, the JavaScript glue and TypeScript types. Like the binaries, it is listed in `checksums.txt` and has a GitHub build provenance attestation.

Loading the module sets `globalThis.appitoolMarketing`:

| Function | Returns |
|:---|:---|
| `render(layout, content, options?)` | `Promise<{ jpeg: Uint8Array, warnings: string[], textColors: Record<string, string> }>` |
| `schema(type?)` | `{ document, path, type, description }[]` for `"layout"`, `"content"` or both (the same fields as `appitool marketing schema`) |

- `layout` and `content` are JSON strings, the same formats as the files above.
- `options.font` (required, since there is no system font) and `options.fallbackFonts` take a `Uint8Array`, a `data:` URL or base64. Add a color emoji font to `fallbackFonts` for emoji.
- `options.files` maps image paths in the content (screenshots, background, bezel, laurels) to `Uint8Array`s. Images can also be `data:` URLs or base64 in the content itself. The module has no network or file access, so URLs and plain paths can't be loaded.
- `options.textColor`, `options.quality` (0–1, default 0.9) and `options.rightToLeft` work like `--text-color`, `--quality` and `--rtl`.

```js
import { init } from "./appitool-marketing/index.js";

await init();
const { jpeg, warnings } = await globalThis.appitoolMarketing.render(layoutJSON, contentJSON, {
  font: new Uint8Array(await (await fetch("Roboto.ttf")).arrayBuffer()),
  files: { "screenshot.png": screenshotBytes },
});
```

In Node.js, import `instantiate` from `appitool-marketing/instantiate.js` and `defaultNodeSetup` from `appitool-marketing/platforms/node.js`, then call `await instantiate(await defaultNodeSetup())`. Run `npm install` in the package folder first: the glue depends on `@bjorn3/browser_wasi_shim` (bundlers resolve it the same way). `scripts/marketing-wasm-smoke.mjs` is a complete Node.js example.

### Building it

The package is the `MarketingRendererWeb` target, built with [JavaScriptKit](https://github.com/swiftwasm/JavaScriptKit)'s PackageToJS plugin. It needs the swift.org toolchain (Xcode's Swift can't target WebAssembly), the Swift SDK for WebAssembly of exactly the same version, and [`wasm-opt`](https://github.com/WebAssembly/binaryen) (binaryen), which strips debug info and optimizes for size:

```bash
swift sdk install https://download.swift.org/swift-6.4.3-release/wasm-sdk/swift-6.4.3-RELEASE/swift-6.4.3-RELEASE_wasm.artifactbundle.tar.gz --checksum 5f24408dc9737ce4cb23b7e3ed4306cabfa02cc02f22ab260b14579b955d4b12
bash scripts/build-marketing-wasm.sh <version>
```

The script writes `.build/marketing-wasm/appitool-marketing` and `appitool-marketing-wasm.tar.gz`, the same as the release. The Docker image's `wasm` command runs it on Linux. On WebAssembly the renderer uses FoundationEssentials instead of Foundation, which leaves out ICU and keeps the module tens of MB smaller.

## Vendored libraries

| Library | Version | Used for | License |
|:---|:---|:---|:---|
| [HarfBuzz](https://harfbuzz.github.io) | 15.2.0 | Text shaping, variable font axes, glyph outlines, color glyph (emoji) paint commands | Old MIT (`Sources/CHarfBuzz/COPYING`) |
| [stb_image](https://github.com/nothings/stb) | 2.34 | PNG/JPEG decoding | Public domain / MIT |
| [stb_image_write](https://github.com/nothings/stb) | 1.19 | JPEG/PNG encoding. Local change: no JPEG chroma subsampling (4:4:4), so colored edges stay sharp | Public domain / MIT |

Rasterization (text and image drawing, masks, opacity, color emoji gradients and blend modes) is appitool's own Swift code (`Sources/MarketingRenderer`).
