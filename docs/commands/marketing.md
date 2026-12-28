# `appitool marketing`

Renders store marketing images (App Store / Google Play screenshots with a headline, tags, a phone frame and a footer) as JPEG or PNG. Two JSON files describe an image:

- **Layout** (`--layout`): where everything goes: the reference canvas, the header, tags, image and footer slots, font sizes and weights. Reusable across apps and languages.
- **Content** (`--content`): what goes there: output size, texts (plain, or styled spans with their own font, size, weight and color), screenshots, background, phone frames and laurel images.

`marketing batch` renders many images at once (slides × locales × sizes) from one manifest, straight into the `<locale>/<type>/` folders `apple assets upload` and `google assets upload` read.

Rendering uses appitool's built-in MarketingRenderer library (HarfBuzz text shaping, its own raster engine, PNG/JPEG codecs). It does not use CoreGraphics or CoreText, so macOS and Linux produce the same image from the same fonts. Input images can be PNG or JPEG.

## Synopsis

```bash
appitool marketing render --layout <source> --content <path> [options]
appitool marketing batch -f <manifest> [-o <dir>] [--locale <locale>] [--target <name>] [-n <slide>] [--dry-run]
appitool marketing schema [-t layout|content|batch]
appitool marketing template [-t content|batch] [-o <path>]
appitool marketing validate --layout <source>
```

## `appitool marketing render`

Renders one image.

| Option | Default | Description |
|:---|:---|:---|
| `--layout <source>` | — (required) | Layout JSON as a file path, `file://` URL or http(s) URL. |
| `--content <path>` | — (required) | Content JSON file. Relative image paths in it are resolved against its folder (then the current folder). |
| `-o, --output <path>` | `<content name>-<layout name>.jpg` (`.png` with `--format png`) next to the content file | Output file. Missing folders are created. E.g. `promo.json` with `layouts/large-header.json` writes `promo-large-header.jpg`; with `https://…/layouts/7.json`, `promo-7.jpg`. |
| `--font <source>` | System font | TrueType/OpenType font (`.ttf`/`.otf`) as a path or http(s) URL (also `file://`, `data:` URL or base64). Relative paths are resolved against the current folder. See [Fonts](#fonts). |
| `--fallback-font <source>` | System color emoji font | Font for characters the main font lacks (e.g. Arabic, CJK, emoji). Repeat to add more; tried in order. See [Color emoji](#color-emoji). |
| `--named-font <name=font>` | — | Extra font under a name, e.g. `accent=Playfair-Italic.ttf`, for [words](#styled-text-spans) (`"font": "accent"`) and [layout](#layout-json) texts (`font.name`). Same sources as `--font`. Repeat to add more. `main` is reserved for the main font. See [Named fonts](#named-fonts). |
| `--text-color <hex>` | Picked per text | `#RRGGBB` or `#RGB` for every text without a [span](#styled-text-spans) color of its own. Without it, each text (header, tags, footer) gets dark gray (`#333333`) or white, whichever reads better over the pixels behind it. See [Text color](#text-color). |
| `--quality <0-1>` | `0.9` | JPEG quality. Ignored for PNG. |
| `--format <format>` | `jpeg` | `jpeg` or `png`. PNG has no alpha channel (RGB) unless [`bg_color`](#content-json) has transparency (`#RRGGBBAA` or `transparent`), then it is RGBA. App Store Connect product page header images must be PNG without alpha. JPEG can't store transparency, so a transparent `bg_color` is an error with `jpeg`. |
| `--rtl` | Off | Lays out header, footer and tags right-to-left: `leading` alignment becomes the right edge and tags start from the right edge. The text's language is not inspected; use it for Arabic, Hebrew, etc. |

Warnings (truncated text, dropped tags, low contrast, missing glyphs, …) are printed with 🟡 and do not fail the command. Errors (missing keys, invalid values, unreadable images or fonts) exit with a non-zero status.

## `appitool marketing batch`

Renders every slide for every locale and target size from one [batch manifest](#batch-manifest) and writes `<output>/<target path>/<slide name>.jpg` (`.png` with `render.format` `"png"`). Everything is checked first (layouts loaded, every merged content decoded and validated, output paths unique), so an error stops the run before any file is written. Images are then rendered in parallel (one per CPU core); fonts are loaded once per distinct font set.

| Option | Default | Description |
|:---|:---|:---|
| `-f, --file <path>` | — (required) | Batch manifest JSON. |
| `-o, --output <dir>` | The manifest's `output` (relative to the manifest) | Output folder (relative to the current folder). |
| `--locale <locale>` | All locales | Render only this locale. Repeat for more. Unknown names are an error. |
| `--target <name>` | All targets | Render only the target with this `name`, e.g. `--target iphone --target ipad`. Repeat for more. Unknown names are an error; targets without a name can't be picked. |
| `-n, --name <slide>` | All slides | Render only this slide, by its name in the manifest (without the number a target's `slides` adds). Repeat for more. Unknown names are an error. |
| `--dry-run` | Off | List the files that would be written (with their sizes) without rendering. |

If the chosen locales, targets and slides have no image in common, the command fails.

Warnings are printed per image with its slide, locale and target, and do not fail the command.

## `appitool marketing schema`

Prints every layout, content or batch manifest JSON key with its JSON type (`integer`, `number`, `string`, `object`, `array`, `enum`) and its rules (ranges, allowed values, what an empty value means), one line per key. Array items are written as `[]`, e.g. `images[].path`. Use it to write or check JSON files without opening this page; the [Content JSON](#content-json) and [Layout JSON](#layout-json) sections below explain the same keys in more detail.

| Option | Default | Description |
|:---|:---|:---|
| `-t, --type <layout\|content\|batch>` | All | Which JSON to describe. Without it, the layout, content and batch manifest references are printed. |

```text
$ appitool marketing schema -t content
Content JSON: what goes on one image. Only width and height are required; a missing key …

width              integer         100...8000. Output width in pixels.
height             integer         100...8000. Output height in pixels.
header             string | array  Headline: a string, or spans joined as they are (no added spaces). …
header[].text      string          Span text. footer and tags[].text take the same spans.
…
```

## `appitool marketing template`

Prints a starting file: an empty content JSON with every key present (`width` and `height` are `0`; set them before rendering), or an example batch manifest.

| Option | Default | Description |
|:---|:---|:---|
| `-t, --type <content\|batch>` | `content` | `content`: every content key, empty. `batch`: an example [batch manifest](#batch-manifest). |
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

# Another font for the words that ask for it ("font": "accent")
appitool marketing render --layout layout.json --content promo.json \
  --font Inter.ttf --named-font accent=Playfair-Italic.ttf

# Fonts from URLs, fixed text color
appitool marketing render --layout layout.json --content promo.json \
  --font https://example.com/Inter.ttf --text-color "#FFFFFF"

# PNG without alpha (opaque bg_color), e.g. an App Store Connect product page header
appitool marketing render --layout header.json --content header.json --font Roboto.ttf --format png

# PNG with alpha: set "bg_color": "transparent" (or "#RRGGBBAA") in the content file
appitool marketing render --layout layout.json --content overlay.json --font Roboto.ttf \
  --format png --text-color "#FFFFFF"

# Check a layout before using it
appitool marketing validate --layout my-layout.json

# List every content key with its type and rules
appitool marketing schema -t content

# Render a whole store set (slides × locales × sizes), then upload it
appitool marketing template -t batch -o marketing.json
appitool marketing batch -f marketing.json --dry-run
appitool marketing batch -f marketing.json -o store
appitool apple assets upload -f store/apple --sync
appitool google assets upload -f store/google --sync
```

## Example files

The docs site serves example layouts, content files and assets, so they can be used by URL or downloaded as a starting point:

| File | Description |
|:---|:---|
| [`layouts/large-header.json`](/marketing/layouts/large-header.json) | Large header, tags below it, the screenshot bleeds off the bottom; the footer is drawn over the screenshot. |
| [`layouts/small-header.json`](/marketing/layouts/small-header.json) | Smaller header and tags, the screenshot bleeds off the bottom; the footer is drawn over the screenshot. |
| [`layouts/top-screenshot.json`](/marketing/layouts/top-screenshot.json) | The screenshot bleeds off the top, with the footer and tags below it; the header is drawn over the screenshot. |
| [`examples/two-phones-layout.json`](/marketing/examples/two-phones-layout.json) | Two image slots, phones turned ±6° around their bottom center (use with `examples/two-phones.json`). |
| [`layouts/centered-shadow.json`](/marketing/layouts/centered-shadow.json) | Like `large-header`, with centered header, footer and tags and a soft drop shadow under the phone. |
| [`examples/custom-layout.json`](/marketing/examples/custom-layout.json) | Tags above a black-weight header, packed from the leading edge. |
| `examples/*.json` | Content files: `basic`, `basic3`, `bg-image`, `long-text`, `empty`, `arabic-rtl` (render with `--rtl`), `two-phones`, `spans` (styled spans, a rounded frameless screenshot). Their image paths are relative to `examples/`. |
| [`examples/batch-manifest.json`](/marketing/examples/batch-manifest.json) | Batch manifest: 2 slides × 2 locales (`en-US`, `tr`) × 2 sizes (App Store, Google Play) with the example files. |
| [`examples/slides-per-target-manifest.json`](/marketing/examples/slides-per-target-manifest.json) | Batch manifest: own slides, order and texts for an iPhone and an iPad target, 2 locales. |
| `examples/assets/laurel-leading.png`, `laurel-trailing.png` | Placeholder laurel branches for the `laurel` tag style. Use your own PNGs in a real design. |
| `examples/mist_blue.png` | Example phone frame (bezel). |

`scripts/render-marketing-examples.sh` renders every example content file with every example layout, and every `*-manifest.json` with `marketing batch`, into `.build/marketing-examples/`.

## Gallery

Rendered by `marketing batch` and `marketing render` from the test cases in [`examples/marketing/`](https://github.com/appibara-ltd/appitool/tree/main/examples/marketing) of the repository (dummy screenshots, real iPhone bezels). Images are scaled down for the page; the sets are 1320×2868 unless a size is named, the single cases 1290×2796.

### Store sets

Batch manifests in `examples/marketing/sets/`, 5 slides each, rendered per locale for iPhone 6.9" and 6.1", iPad 13" and an Android phone.

**Inkwell** (`inkwell.json`, `en-US`): a gradient per slide, colored spans, laurel tags, a per-image bezel in the third slide, frameless cards and a radial glow.

<div class="marketing-strip">

![Inkwell slide 1](/marketing/gallery/inkwell-01-hero.jpg)
![Inkwell slide 2](/marketing/gallery/inkwell-02-organize.jpg)
![Inkwell slide 3](/marketing/gallery/inkwell-03-sync.jpg)
![Inkwell slide 4](/marketing/gallery/inkwell-04-focus.jpg)
![Inkwell slide 5](/marketing/gallery/inkwell-05-loved.jpg)

</div>

**Pulse** (`pulse.json`, `ar` with `rtl: true` and an Arabic fallback font): shown right to left, in reading order.

<div class="marketing-strip rtl">

![Pulse Arabic slide 1](/marketing/gallery/pulse-ar-01-hero.jpg)
![Pulse Arabic slide 2](/marketing/gallery/pulse-ar-02-streaks.jpg)
![Pulse Arabic slide 3](/marketing/gallery/pulse-ar-03-insights.jpg)
![Pulse Arabic slide 4](/marketing/gallery/pulse-ar-04-together.jpg)
![Pulse Arabic slide 5](/marketing/gallery/pulse-ar-05-free.jpg)

</div>

**Lumen** (`lumen-panorama.json`, `en-US`): a panorama. Each slide's `bg_gradient` (angle 90) starts with the color the previous one ends with, each slide has a large phone of its own in front, and a smaller tilted phone sits behind them on every slide boundary: slide *n*'s layout puts an image slot at `x` = canvas width, slide *n + 1*'s the same slot (size, `y`, rotation, screenshot) at `x` = 0, so each slide draws one half and the slides join into one picture in the store. Layout coordinates scale with the output size, so the halves also meet at other sizes.

<div class="marketing-strip panorama">

![Lumen slide 1](/marketing/gallery/lumen-01-hero.jpg)
![Lumen slide 2](/marketing/gallery/lumen-02-presets.jpg)
![Lumen slide 3](/marketing/gallery/lumen-03-compare.jpg)
![Lumen slide 4](/marketing/gallery/lumen-04-batch.jpg)
![Lumen slide 5](/marketing/gallery/lumen-05-pro.jpg)

</div>

**One slide, four targets** (Inkwell's first slide): iPhone 6.9" (1320×2868), iPhone 6.1" (1179×2556), the named target `ipad` (2048×2732, with its own layout, bezel and screenshot) and `android` (1080×1920, with a slide target layout and the generic bezel). See [Batch manifest](#batch-manifest).

<div class="marketing-strip">

![iPhone 6.9 inch](/marketing/gallery/targets-iphone-69.jpg)
![iPhone 6.1 inch](/marketing/gallery/targets-iphone-61.jpg)
![iPad 13 inch](/marketing/gallery/targets-ipad-pro-129.jpg)
![Android phone](/marketing/gallery/targets-android-phone.jpg)

</div>

### Layouts and content

Phones and frames: a centered hero with laurel tags and a drop shadow; every content key; span colors and opacity; a [named font](#named-fonts) for single words and the footer, with a larger number (`scale`); two tilted phones with a per-image bezel; two phones seen at an angle; a fan of three (default bezel, per-image bezel, frameless); frameless screenshots with `corner_radius`; tilted phones bleeding off the canvas.

<div class="marketing-strip">

![Hero](/marketing/gallery/case-03-hero.jpg)
![Every key](/marketing/gallery/case-04-classic-every-key.jpg)
![Span colors and opacity](/marketing/gallery/case-07-span-colors-opacity.jpg)
![Named fonts](/marketing/gallery/case-47-named-fonts.jpg)
![Two phones](/marketing/gallery/case-14-two-phones-per-image-bezel.jpg)
![Angled phones](/marketing/gallery/case-46-angled-frames.jpg)
![Three phones](/marketing/gallery/case-15-three-phones-mixed-frames.jpg)
![Frameless corners](/marketing/gallery/case-16-frameless-corners.jpg)
![Bleed](/marketing/gallery/case-31-bleed-tilted.jpg)

</div>

Scripts and emoji: Arabic with `--rtl`, CJK and color emoji through fallback fonts.

<div class="marketing-strip">

![Arabic](/marketing/gallery/case-21-arabic-rtl.jpg)
![CJK](/marketing/gallery/case-24-cjk.jpg)
![Emoji](/marketing/gallery/case-20-emoji.jpg)

</div>

Background gradients: linear, radial, a scrim above `bg_image` (`layer: above_image`) and hard stops.

<div class="marketing-strip">

![Linear gradient](/marketing/gallery/case-40-gradient-linear.jpg)
![Radial gradient](/marketing/gallery/case-41-gradient-radial.jpg)
![Scrim above the image](/marketing/gallery/case-42-gradient-scrim-above-image.jpg)
![Hard stops](/marketing/gallery/case-44-gradient-hard-stops.jpg)

</div>

Other canvases: iPad 13" (2048×2732) and landscape (2556×1179).

<div class="marketing-strip">

![iPad](/marketing/gallery/case-29-tablet.jpg)
![Landscape](/marketing/gallery/case-30-landscape.jpg)

</div>

`scripts/render-marketing-gallery.sh` (`mise run marketing-gallery`) renders every case and set with a release build into `examples/marketing/rendered/`, with an HTML gallery and the warnings and errors of each case. `scripts/export-marketing-docs-images.sh` (`mise run marketing-docs-images`) then copies the images above into `docs/public/marketing/gallery/`.

## Content JSON

Only `width` and `height` are required. Every other key may be left out and then takes its empty value (`""`, `[]`, or an object with empty values); an empty value leaves its slot blank. Nested objects work the same way: an `images[]` item needs only `path`, a `tags[]` item only `text`, and `bg_gradient`, `bg_image`, `bezel` and `laurel` keys are all optional. Keys are snake_case. The smallest useful content:

```json
{ "width": 1290, "height": 2796, "header": "Write faster", "images": [{ "path": "shot.png" }] }
```

`appitool marketing template` prints every key, with `width` and `height` set to `0` (fill them in) and an empty `bg_color`:

```json
{
  "width": 1290,
  "height": 2796,
  "header": "",
  "images": [],
  "footer": "",
  "tags": [],
  "bg_color": "#EEF3E2",
  "bg_gradient": {
    "type": "linear",
    "angle": 180,
    "center_x": 0.5,
    "center_y": 0.5,
    "radius": 0.5,
    "stops": [],
    "opacity": 1,
    "layer": "below_image"
  },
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
  { "path": "shot1.png", "offset_x": 0, "offset_y": 0, "opacity": 1, "bezel": "", "corner_radius": 0, "screen_anchor": "top center" },
  { "path": "shot2.png", "offset_x": -40, "offset_y": 60, "opacity": 0.85, "bezel": "none", "corner_radius": 48 }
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
| `header`, `footer` | Text: a string or [styled spans](#styled-text-spans). Lines, area and alignment come from the layout (`max_lines`, `frame`, `alignment`). The font shrinks first; if the text still doesn't fit it is cut with "…" and a warning is printed. |
| `images` | Screenshots. `images[i]` goes into the layout's `images[i]` slot. Images beyond the layout's slots are not drawn (warning); slots without an image stay empty. Later images are drawn over earlier ones. |
| `images[].path` | PNG or JPEG: http(s) URL, file path (relative to the content file's folder), `file://` URL, `data:` URL or base64. Empty leaves the slot blank (no frame either). An embedded color profile (e.g. Display P3) is converted to sRGB; see [Color profiles](#color-profiles). |
| `images[].offset_x`, `offset_y` | Shift from the layout's position, in output pixels. Positive `offset_x` moves right, positive `offset_y` moves down. With a bezel, the whole phone moves. |
| `images[].opacity` | 0–1, default `1`. The image blends with what is behind it. With a bezel, screenshot and frame fade together as one piece (with the layout's shadow). |
| `images[].bezel` | This image's frame: `""` (or left out) uses `bezel.path`, `"none"` draws no frame, anything else is a frame source (same sources as `images[].path`). Lets one image mix a framed phone with frameless cards, or different devices. |
| `images[].corner_radius` | Rounds the corners of a frameless screenshot, in output pixels (clamped to half its shorter side). Default `0`. Ignored with a frame, whose screen area already gives the shape. |
| `images[].screen_anchor` | With a frame, the screenshot is scaled to cover the frame's screen area and whatever doesn't fit is cut off. This point of the screenshot stays on the same point of the screen area: `"top center"` keeps the top (status bar) and cuts the bottom, `"center left"` keeps the left side. Same values as `bg_image.position`; `""` or left out means `"center"`. Ignored without a frame (nothing is cut off). |
| `tags` | Tag objects. As many as fit are drawn on one row; a warning names how many were dropped. |
| `tags[].text` | Tag text: a string or [styled spans](#styled-text-spans). `\n` forces a line break. Empty or whitespace-only tags are skipped. Laurels take the color and opacity of the tag's first span. |
| `tags[].style` | `laurel` (text centered between two laurel branches), `plain` (text only) or `""` (the layout's default). |
| `tags[].max_lines` | Maximum lines inside the tag. The text is split into balanced lines so the tag stays as narrow as possible, never inside a word. `0` uses the layout's default. |
| `laurel.leading`, `laurel.trailing` | Left and right laurel branch PNGs (with alpha); same sources as `images[].path`. Scaled to the tag slot's height and tinted with the tag's first span color, else the tags' text color (only the alpha channel is used). Both are required when any tag uses the `laurel` style. |
| `bg_color` | `#RRGGBB` or `#RGB`; empty means white. Always drawn first. `#RRGGBBAA` (alpha `00`–`FF`) or `transparent` leaves the background (partly) transparent where nothing else is drawn; this needs PNG output (`--format png`). Automatically picked text colors treat transparent areas as black, so set `--text-color` for text over them. |
| `bg_gradient` | Optional linear or radial gradient; see [Background gradient](#background-gradient). No `stops` means none. |
| `bg_image.path` | Background image; same sources as `images[].path`. Empty means none. |
| `bg_image.position` | Anchor: `top left`, `top center`, `top right`, `center left`, `center`, `center right`, `bottom left`, `bottom center`, `bottom right`. That point of the image sits on the same point of the canvas. Empty means `top left`. |
| `bg_image.offset_x`, `offset_y` | Shift in output pixels; positive `offset_x` moves right and positive `offset_y` moves down, whatever the `position`. May be negative or fractional. |
| `bg_image.opacity` | 0–1. The image blends with `bg_color` behind it: `0` shows only `bg_color`, `1` the opaque image. |
| `bezel.path` | Phone frame PNG (with alpha); same sources as `images[].path`. Empty means no frame. Used by every image whose `bezel` is empty. |

A background image at least as large as the canvas is drawn at its own pixel size and cropped, never scaled down. A smaller one (in either dimension) is scaled up, keeping its aspect ratio, just enough to cover the canvas, then placed and cropped the same way. Where an offset uncovers the canvas, `bg_color` shows. Draw order: `bg_color`, `bg_gradient` (layer `below_image`), `bg_image`, `bg_gradient` (layer `above_image`), each image in list order (its shadow, then the image with its bezel), then header, tags and footer.

Images may have at most 268 megapixels (16384 × 16384). The size is read from the file header, so a larger image is rejected before its pixels are decoded.

### Background gradient

`bg_gradient` fills the canvas with a CSS-style gradient. Every key is optional; without `stops` (or with an empty list) nothing is drawn.

```json
"bg_gradient": {
  "type": "linear",
  "angle": 160,
  "stops": [
    { "color": "#1B1B3A", "position": 0 },
    { "color": "#5B2A86", "position": 0.6 },
    { "color": "#FF2D95", "position": 1, "opacity": 0.8 }
  ],
  "opacity": 1,
  "layer": "below_image"
}
```

| Key | Description |
|:---|:---|
| `type` | `linear` (default) or `radial`. |
| `angle` | Linear only. Direction in degrees as in CSS: `0` bottom to top, `90` left to right, `180` (default) top to bottom; -360–360. As in CSS, the gradient line is just long enough that the corners get the first and last colors. |
| `center_x`, `center_y` | Radial only. Center as a fraction of the canvas width / height (`0.5`, `0.5` is the middle, the default); -10–10, so the center may lie outside the canvas. |
| `radius` | Radial only. Radius as a fraction of the canvas diagonal, greater than 0 and at most 10. Default `0.5` (from the middle, the corners get the last color). |
| `stops` | 2–64 stops in ascending `position` order. Each has `color` (`#RRGGBB` or `#RGB`, required), `position` (0–1, required) and `opacity` (0–1, default `1`). Two stops at the same position make a hard edge. Before the first and after the last stop their colors continue. |
| `opacity` | 0–1, default `1`. Multiplied with every stop's opacity. |
| `layer` | `below_image` (default): over `bg_color`, under `bg_image`. `above_image`: over `bg_image` and under the screenshots, e.g. a transparent-to-black scrim that keeps the footer readable on a photo. |

Colors are interpolated like CSS gradients (premultiplied sRGB, so a transparent stop fades without a gray fringe), and the result is dithered so that slow gradients don't show bands in 8-bit JPEG output. Text colors picked automatically (no span color and no `--text-color`) are chosen from the pixels behind each text, gradient included.

### Bezel (phone frame)

The screen area is found from the PNG's alpha channel: the transparent region around the image center, enclosed by the frame (rounded corners included). No extra settings; if there is no enclosed transparent area at the center, rendering fails.

- The frame is scaled so its screen area is exactly as wide as the layout's image slot, and the screen area's center sits on the slot's center. The phone's position depends on the screen area's aspect ratio, not on the screenshot.
- The screenshot keeps its aspect ratio and is scaled from the center just enough to cover the screen area; whatever falls outside it (under the frame too) is clipped.
- `bezel.path` applies to every image; an image's own `bezel` replaces it (`"none"` for no frame). Each distinct frame is loaded and analyzed once. A slot whose image `path` is empty gets no frame either.
- The frame is drawn scaled up, so use a PNG at least as wide as the phone in the output (e.g. 1200 px) for sharp edges.

#### Frames seen at an angle

A frame can show the phone from the side: the screenshot is then drawn in perspective onto its screen. The corners of the screen are stored in the PNG itself, in a `tEXt` chunk with the keyword `appitool-screen`. Nothing changes in the content or layout JSON.

```json
{"version":1,"size":[1206,2622],"corners":[[594.74,54.11],[1630.82,36.33],[1126.71,2504.27],[0.44,2352.64]]}
```

| Key | Meaning |
|---|---|
| `version` | `1` |
| `size` | Width and height of the flat screen, e.g. its pixels. Only the aspect ratio matters. |
| `corners` | Where the top left, top right, bottom right and bottom left corner of the screen are in the PNG, in pixels from its top left. Use the corners as they would be without rounding; they may lie under the frame or outside the image. |

This adds them to a frame with Python and [Pillow](https://python-pillow.org):

```python
from PIL import Image
from PIL.PngImagePlugin import PngInfo

info = PngInfo()
info.add_text("appitool-screen", '{"version":1,"size":[1206,2622],"corners":[[594.74,54.11],[1630.82,36.33],[1126.71,2504.27],[0.44,2352.64]]}')
Image.open("frame.png").save("frame-angled.png", pnginfo=info)
```

- The layout's `width` is the width of the transparent screen area, i.e. of the tilted screen's bounding box. Rotation, offsets, opacity and shadow work as for other frames.
- The screenshot covers the flat screen before it is tilted, so `screen_anchor` works along the phone: `top center` keeps the status bar at its top.
- Invalid data (not four corners, not clockwise, not convex) fails the render.
- Image optimizers often remove text chunks. Without it the frame counts as one seen from the front, and the screenshot is drawn flat behind it, without an error: exclude these files or keep their metadata.

### Styled text (spans)

`header`, `footer` and `tags[].text` take either a string or an array of spans. Spans are joined exactly as written (no spaces are added between them), so a style can change in the middle of a word:

```json
"header": [
  { "text": "CASE", "weight": "black", "color": "#F5C451" },
  { "text": "CLOSED\n", "weight": "regular", "opacity": 0.75 },
  { "text": "before midnight" }
]
```

| Key | Description |
|:---|:---|
| `text` | Required. The span's text; `\n` forces a line break. |
| `weight` | `regular` … `black` (as in the layout). Default: the slot's layout weight. Needs a variable font (see [Fonts](#fonts)). |
| `color` | `#RRGGBB` or `#RGB`. Default: `--text-color`, else the color picked for the text (see [Text color](#text-color)). |
| `opacity` | 0–1, default `1`. |
| `font` | Name of a [named font](#named-fonts), or `main` for the main font. Default: the slot's layout font. |
| `scale` | 0.5–3, default `1`. Size relative to the text around it, on the same baseline, e.g. a big number or a script font that looks too small. Shrinks with the text. |

- A one-span array styles the whole text, e.g. a faded footer: `[{ "text": "Free for 30 days", "opacity": 0.7 }]`.
- Line breaking runs on the joined text, so a word made of several spans is never split between them. To keep a whole tag on one line, give it `"max_lines": 1`; to keep only some words together, join them with no-break spaces (`\u00a0`, also U+2007 and U+202F). Spaces at the start and end of each line are dropped, so centered and trailing lines line up with the frame.
- Different weights, fonts and scales are shaped separately (HarfBuzz); the whole line stays the shaping context, so Arabic letters still join across a style change. Where the font changes inside an Arabic word, the joined strokes may not line up; change it between words.
- The text shrinks and truncates as one block; "…" takes the style of the last character kept.
- Text without spans is written back as a plain string by `template` and the library's encoder.

### Tags and laurels

- If a tag's text doesn't fit the tag slot's height (e.g. several lines), the font shrinks for that tag.
- Laurel branches are drawn at the slot's height, keeping their aspect ratio; a tag is as wide as branch + text + branch.
- With the `space_between` distribution, the first and last tags touch the slot's edges and the gaps between tags are equal. `center` packs them in the middle of the slot with `min_gap` between them.

## Layout JSON

The easiest start is copying one of the [example layouts](#example-files). All values are pixels on the `canvas` (values from Figma can be used as they are). When the output size differs, x and widths scale with the output width, y and heights with the output height; font sizes, gaps and the image width scale with the smaller of the two factors.

| Key | Description |
|:---|:---|
| `version` | Currently `1`. |
| `canvas` | Reference canvas: `width`, `height`. |
| `header`, `footer` | `frame` (`x`, `y`, `width`, `height`), `font` (`max_size`, `min_size`, `weight`, and optional `name`: a [named font](#named-fonts) for the whole text), `line_height` (multiple of the font size), `max_lines`, and optional `alignment`: `leading` (default), `center` or `trailing`. Leading and trailing follow the writing direction: with `--rtl`, `leading` is the right edge. |
| `tags` | `frame`, `font` (`size`, `weight`, and optional `name`: a [named font](#named-fonts) for every tag), `style` (`laurel` or `plain`, the tags' default), `max_lines` (default lines per tag, at least 1), `min_gap`, `distribution`: `space_between` (edge to edge, equal gaps), `leading` (packed from the start with `min_gap` between tags) or `center` (packed in the middle with `min_gap` between tags). |
| `images` | Image slots (may be empty). Each has `width`, `anchor`, `x`, `y`, `rotation`. The image's `anchor` point is placed at (`x`, `y`); `anchor` takes the same nine values as `bg_image.position`. Horizontally `left` puts the left edge, `center` the middle and `right` the right edge at `x`; vertically `top` puts the top edge at `y` (the image bleeds off the bottom), `center` the middle and `bottom` the bottom edge (it bleeds off the top). The height follows the image's aspect ratio, and the image may run past any canvas edge. With a bezel, the slot is the frame's screen area. The content's `offset_x` / `offset_y` are added to this position. `x` must be within the canvas width and `y` within its height. |
| `images[].rotation` | `anchor` and `degree`. The screenshot and bezel turn together as one device by `degree` around their `anchor` point. `degree` is a whole number from -360 to 360: positive turns clockwise, negative counter-clockwise, `0` not at all. `anchor` takes the same nine values, relative to the device's bounds (the bezel's outer edges, or the screenshot without a bezel). Position and offsets apply first, then the rotation. |
| `images[].shadow` | Optional drop shadow of the device's shape (screenshot and frame, rotated, rounded corners included), drawn just before the device, so later devices shadow earlier ones. Every key is optional: `color` (default `#000000`), `opacity` (0–1, default `0` = no shadow; multiplied by the content image's opacity), `blur` (0–1000, blur radius as in CSS `box-shadow`, default `0` = hard edge), `offset_x`, `offset_y` (-10000–10000, positive moves right / down, default `0`). `blur` and the offsets are layout pixels and scale like the image width. |

`weight`: `regular`, `medium`, `semibold`, `bold`, `heavy`, `black`.

```json
"images": [
  {
    "width": 1032, "anchor": "top center", "x": 645, "y": 979,
    "rotation": { "anchor": "center", "degree": 0 },
    "shadow": { "color": "#000000", "opacity": 0.45, "blur": 80, "offset_x": 0, "offset_y": 40 }
  }
]
```

The shadow is the device's alpha, blurred with three box blurs per axis (indistinguishable from a Gaussian, at the same cost for any radius), filled with `color`.

Every key is required except `header.alignment`, `footer.alignment`, `font.name` and `images[].shadow`. Layouts are validated when read: a missing key, an unknown value, a frame outside the canvas or `min_size > max_size` fails with a message naming the key.

## Batch manifest

A manifest lists locales, target sizes and slides; `marketing batch` renders every slide for every locale and target. `appitool marketing template -t batch` prints a starting manifest and `appitool marketing schema -t batch` lists every key.

```json
{
  "version": 2,
  "output": "store",
  "render": { "font": "fonts/Inter.ttf", "fallback_fonts": [], "text_color": "", "quality": 0.9, "format": "jpeg", "rtl": false },
  "content": { "bg_color": "#0C0A09", "bezel": { "path": "bezel.png" } },
  "locales": {
    "en-US": {},
    "ar": { "render": { "rtl": true, "fallback_fonts": ["fonts/NotoSansArabic.ttf"] } }
  },
  "targets": [
    { "name": "iphone", "path": "apple/{locale}/iphone-67", "width": 1320, "height": 2868, "slides": ["hero", "clues"] },
    {
      "name": "ipad", "path": "apple/{locale}/ipad-pro-129", "width": 2048, "height": 2732,
      "layout": "layouts/tablet.json", "slides": ["clues", "hero"], "render": {}, "content": { "bezel": { "path": "ipad-bezel.png" } }
    },
    { "name": "android", "path": "google/{locale}/phone", "width": 1080, "height": 1920, "slides": ["hero"] }
  ],
  "slides": [
    {
      "name": "hero",
      "layout": "layouts/large-header.json",
      "content": { "images": [{ "path": "screenshots/{locale}/home.png" }] },
      "locales": {
        "en-US": { "content": { "header": "Crack the case before midnight" } },
        "ar": { "content": { "header": "حل القضية قبل منتصف الليل" } }
      },
      "targets": {
        "ipad": {
          "layout": "", "render": {}, "content": { "images": [{ "path": "screenshots/{locale}/ipad-home.png" }] },
          "locales": { "en-US": { "content": { "header": "Crack the case on the big screen" } } }
        },
        "android": { "layout": "layouts/android.json" }
      }
    },
    {
      "name": "clues",
      "layout": "layouts/large-header.json",
      "content": { "images": [{ "path": "screenshots/{locale}/clues.png" }] },
      "locales": {
        "en-US": { "content": { "header": "Every clue counts" } },
        "ar": { "content": { "header": "كل دليل مهم" } }
      }
    }
  ]
}
```

| Key | Description |
|:---|:---|
| `version` | `1` or `2`. `2` is needed for [slides per target](#slides-per-target) and texts per target and locale. |
| `output` | Output folder, relative to the manifest. Optional; default the manifest's folder. `-o` overrides it. |
| `render` | Optional render settings, all optional: `font`, `fallback_fonts`, `fonts` (name → font file, see [Named fonts](#named-fonts)), `text_color`, `quality` (0–1, default 0.9), `format` (`"jpeg"` or `"png"`, default `"jpeg"`), `rtl` (default false); the same as `render`'s options. Like every render setting, `format` can be set per locale, slide or target, e.g. `{ "path": "apple/{locale}/header", "width": 3840, "height": 1646, "render": { "format": "png" } }` writes that target's files as `.png`. Unknown keys are an error. |
| `content` | Optional content keys shared by every image (any [content](#content-json) key except `width` / `height`). |
| `locales` | Locale name → `{ "render": …, "content": … }` (both optional). At least one; rendered in name order. |
| `targets[]` | `path` (folder under `output`), `width`, `height` (100–8000). At least one. Optional: `name` (unique; lets slides give settings for this target), `layout` (used by every slide for this target, e.g. a tablet layout), `slides` ([own slides and order](#slides-per-target)), `render` and `content` (e.g. the tablet's bezel and screenshots). |
| `slides[]` | `name` (output file name without extension, unique, no slashes; a prefix such as `01-` keeps the store order), `layout` (file path relative to the manifest, `file://` or http(s) URL), and optional `render`, `content` and `locales` (locale name → `{ "render", "content" }`, e.g. the slide's texts per locale; locales must be in `locales`) and `targets` (target name → `{ "layout", "render", "content", "locales" }`: this slide's settings for a named target, with `locales` for its texts per locale there; names must match a `targets[].name`). |

- **Merging:** each image's content is `content`, then `locales.<locale>.content`, then `slides[].content`, then `slides[].locales.<locale>.content`, then `targets[].content`, then `slides[].targets.<name>.content`, then `slides[].targets.<name>.locales.<locale>.content`, then the target's `width` and `height`. Objects merge key by key; strings, numbers and arrays replace (an `images` list is replaced as a whole). `render` settings merge in the same order. The result is read as normal content, so missing keys take their defaults.
- **Layout per target:** `slides[].targets.<name>.layout`, else the target's `layout`, else the slide's `layout`. A target with a different aspect ratio (an iPad next to iPhones) usually needs its own layout and screenshots: without them the phone layout is only scaled (x and widths by the width, y and heights by the height, fonts and image widths by the smaller factor).
- **`{locale}`** in any string (paths, texts, target paths, fonts) becomes the locale being rendered.
- **Paths:** relative image, font, layout and output paths resolve against the manifest's folder.
- **Output:** `<output>/<target path>/<slide name>.jpg` (`.png` with `render.format` `"png"`). With target paths `apple/{locale}/<slot>` and `google/{locale}/<type>`, the folders are the `<locale>/<type>/` trees [`apple assets upload`](/commands/apple) and [`google assets upload`](/commands/google) read; use App Store Connect locales (e.g. `en-US`) and Google Play locales (e.g. `en-US`, `tr-TR`) as their store expects, with separate manifests or targets if they differ. A target path such as `google-product-pages/winter-sale/{locale}/phone` renders into a [Google product page](/commands/google#product-pages-appitool-google-product-pages).
- Two images writing the same file (e.g. two locales with a target path without `{locale}`) are an error.

### Slides per target

By default every target renders every slide. In a manifest with `"version": 2`, a target with `slides` renders only the slides it names, in that order, so an iPad can have fewer, more or other slides than an iPhone:

```json
"targets": [
  { "name": "iphone", "path": "apple/{locale}/iphone-67", "width": 1320, "height": 2868, "slides": ["hero", "clues", "pricing"] },
  { "name": "ipad", "path": "apple/{locale}/ipad-pro-129", "width": 2048, "height": 2732, "slides": ["board", "hero"] }
]
```

- **File names:** the stores order screenshots by file name, so these targets number their files by position: `01-hero.jpg` for the iPhone, `01-board.jpg` and `02-hero.jpg` for the iPad. Give the slides names without a number (`hero`, not `01-hero`). Targets without `slides` write `<slide name>.jpg`.
- **Filters** don't change the numbers: `-n hero --target ipad` writes `02-hero.jpg`.
- **Texts per target and locale:** `slides[].targets.<name>.locales.<locale>` has its own `render` and `content`, e.g. another headline on the iPad in one language.
- An empty list renders nothing for that target, with a warning. An unknown slide name and a slide named twice are errors. A slide that no target uses is not rendered.
- Files of an earlier run are not deleted. After changing a target's slides, render into an empty output folder before uploading it.
- `slides` and `locales` under a target need version `2`; in a version `1` manifest they are errors. appitool releases that don't know them refuse version `2`, instead of rendering every slide.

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
- **Static fonts** (e.g. `Inter-Bold.ttf`): every text uses the font's own weight. If the layout and spans use several weights, a warning says they were not applied.
- **Fallback fonts** (`--fallback-font`): characters the main font lacks (e.g. Arabic, Japanese, ★) are looked up in the fallbacks in order. Characters no font has are drawn as the font's missing-glyph box, with a warning naming the field. Roboto has no Arabic, for example; pass an Arabic font (e.g. Noto Sans Arabic) for Arabic text.
- Text is shaped with HarfBuzz: Arabic joining, ligatures and kerning apply. Mixed right-to-left and left-to-right text is ordered with a simplified bidi algorithm.
- `.ttc` collections use their first face.

### Named fonts

Besides the main font, an image can use more fonts, each under a name: for single words, or for a whole header, footer or all tags. In a [batch manifest](#batch-manifest) they are listed in `render.fonts`; for one image, pass `--named-font`:

```json
"render": { "font": "fonts/Inter.ttf", "fonts": { "accent": "fonts/Playfair-Italic.ttf" } },
"locales": {
  "en-US": {},
  "ar-SA": { "render": { "rtl": true, "fonts": { "accent": "fonts/NotoNaskhArabic.ttf" } } }
}
```

```json
"header": [
  { "text": "Plan your " },
  { "text": "perfect", "font": "accent", "scale": 1.15 },
  { "text": " day" }
]
```

- **Whole texts:** `font.name` in the layout's `header`, `footer` or `tags`, e.g. `"font": { "name": "accent", "max_size": 120, "min_size": 60, "weight": "bold" }`. A span's own `font` wins; `"font": "main"` goes back to the main font.
- **Per locale:** `fonts` merges name by name, so a locale can point `accent` to a font with its letters without changing any text.
- **Missing letters** come from the main font, then the fallback fonts. Named fonts are never used for text that doesn't ask for them.
- **Line height:** a line with a named font or a `scale` above 1 gets more room when it is taller than the main font. The extra height counts when the text is fitted into its frame.
- **Weights** apply if the named font is variable. A static one keeps its own weight, with a warning if a span using it sets a `weight` or its texts have several weights.
- **Italics** need an italic font file; upright fonts are not slanted.
- An unknown name, the name `main` in `fonts`, and a `scale` outside 0.5–3 are errors. appitool 0.13.8 and older refuse a manifest with `render.fonts`, but ignore `scale`.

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

A [span](#styled-text-spans) `color` always wins over `--text-color` and the picked color. A text whose spans all have a color (and, for tags, whose laurels do too) is drawn without picking and gets no low-contrast warning.

## WebAssembly

The renderer also ships as a WebAssembly module with a JavaScript API, for browsers and Node.js: every [GitHub release](https://github.com/appibara-ltd/appitool/releases) has `appitool-marketing-wasm.tar.gz` (about 3 MB; the module is about 10 MB uncompressed). It unpacks to an `appitool-marketing` folder with the `.wasm` file, the JavaScript glue and TypeScript types. Like the binaries, it is listed in `checksums.txt` and has a GitHub build provenance attestation.

Loading the module sets `globalThis.appitoolMarketing`:

| Function | Returns |
|:---|:---|
| `render(layout, content, options?)` | `Promise<{ image: Uint8Array, format: "jpeg" \| "png" \| "rgba", width: number, height: number, jpeg?: Uint8Array, warnings: string[], textColors: Record<string, string>, timings: { stage: string, ms: number }[] }>` |
| `schema(type?)` | `{ document, path, type, description }[]` for `"layout"`, `"content"`, `"batch"` or all (the same fields as `appitool marketing schema`) |
| `clearCache()` | Drops the images, finished parts and fonts kept between renders |

- `layout` and `content` are JSON strings, the same formats as the files above (spans, alignment, shadows and per-image bezels included). Batch rendering is CLI-only.
- `options.font` (required, since there is no system font) and `options.fallbackFonts` take a `Uint8Array`, a `data:` URL or base64. Add a color emoji font to `fallbackFonts` for emoji. `options.fonts` maps names to fonts (same types) for [named fonts](#named-fonts).
- `options.files` maps image paths in the content (screenshots, `images[].bezel`, background, bezel, laurels) to `Uint8Array`s. Images can also be `data:` URLs or base64 in the content itself. The module has no network or file access, so URLs and plain paths can't be loaded.
- `options.textColor`, `options.quality` (0–1, default 0.9), `options.format` (`"jpeg"` or `"png"`, default `"jpeg"`) and `options.rightToLeft` work like `--text-color`, `--quality`, `--format` and `--rtl`.
- `options.rawPixels: true` returns the pixels instead of a file, for showing the image right away: `format` is then `"rgba"` and `image` has 4 bytes per pixel (straight alpha, rows from the top), ready for `new ImageData(new Uint8ClampedArray(image.buffer), width, height)`. `options.format` still decides whether the background may be transparent (only `"png"`).
- `image` holds the encoded bytes in `format`. `jpeg` is the same bytes, set only for JPEG output (kept for existing callers).
- `timings` lists the time spent per render stage (loading, background, screenshots and frames, downscaling, shadows, text, JPEG or PNG encoding or copying the pixels), in the order the stages first ran. Each stage counts only its own time, so they add up to the whole render.
- The module keeps decoded images (and their versions shrunk to slot size), frame analyses, blurred shadows and loaded fonts between renders, keyed by their bytes (shadows also by where the device is drawn): rendering the same files again (an editor re-rendering on every change) skips decoding them, and a file replaced under the same name is decoded again. Decoded images are kept up to 256 MB (least recently used dropped first). It also keeps finished parts (up to 96 MB): the picture below the texts, so a render that only changes texts draws just those, and each device with a shadow or opacity, so changing the background or another device doesn't draw it again. The image is the same as without them. `clearCache()` frees them; WebAssembly memory doesn't shrink, but freed memory is reused.

```js
import { init } from "./appitool-marketing/index.js";

await init();
const { image, warnings } = await globalThis.appitoolMarketing.render(layoutJSON, contentJSON, {
  font: new Uint8Array(await (await fetch("Roboto.ttf")).arrayBuffer()),
  files: { "screenshot.png": screenshotBytes },
});
```

In Node.js, import `instantiate` from `appitool-marketing/instantiate.js` and `defaultNodeSetup` from `appitool-marketing/platforms/node.js`, then call `await instantiate(await defaultNodeSetup())`. Run `npm install` in the package folder first: the glue depends on `@bjorn3/browser_wasi_shim` (bundlers resolve it the same way). `scripts/marketing-wasm-smoke.mjs` is a complete Node.js example.

### Building it

The package is the `MarketingRendererWeb` target, built with [JavaScriptKit](https://github.com/swiftwasm/JavaScriptKit)'s PackageToJS plugin. It needs the swift.org toolchain (Xcode's Swift can't target WebAssembly), the Swift SDK for WebAssembly of exactly the same version, and [`wasm-opt`](https://github.com/WebAssembly/binaryen) (binaryen), which strips debug info and optimizes for speed:

```bash
swift sdk install https://download.swift.org/swift-6.4.3-release/wasm-sdk/swift-6.4.3-RELEASE/swift-6.4.3-RELEASE_wasm.artifactbundle.tar.gz --checksum 5f24408dc9737ce4cb23b7e3ed4306cabfa02cc02f22ab260b14579b955d4b12
bash scripts/build-marketing-wasm.sh <version>
```

The script writes `.build/marketing-wasm/appitool-marketing` and `appitool-marketing-wasm.tar.gz`, the same as the release. `mise run marketing-wasm` runs it with the current CLI version. The Docker image's `wasm` command runs it on Linux. On WebAssembly the renderer uses FoundationEssentials instead of Foundation, which leaves out ICU and keeps the module tens of MB smaller. The renderer, stb and HarfBuzz are compiled with WebAssembly SIMD (`-msimd128`), so the module needs a runtime that supports it: every current browser and Node.js 16.4+. The renderer is compiled for speed (`-O`), the rest of appitool for size.

## Vendored libraries

| Library | Version | Used for | License |
|:---|:---|:---|:---|
| [HarfBuzz](https://harfbuzz.github.io) | 15.2.0 | Text shaping, variable font axes, glyph outlines, color glyph (emoji) paint commands | Old MIT (`Sources/CHarfBuzz/COPYING`) |
| [stb_image](https://github.com/nothings/stb) | 2.34 | PNG/JPEG decoding | Public domain / MIT |
| [stb_image_write](https://github.com/nothings/stb) | 1.19 | JPEG/PNG encoding. Local change: no JPEG chroma subsampling (4:4:4), so colored edges stay sharp | Public domain / MIT |

Rasterization (text and image drawing, masks, opacity, drop shadow blur, color emoji gradients and blend modes) is appitool's own Swift code (`Sources/MarketingRenderer`).
