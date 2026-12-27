# Marketing renderer gallery

Test cases for `appitool marketing`, rendered with a release build:

```bash
scripts/render-marketing-gallery.sh            # every case
scripts/render-marketing-gallery.sh arabic     # only cases whose name contains "arabic"
mise run marketing-gallery [arabic]            # the same through mise
```

The Gallery section of `docs/commands/marketing.md` shows a selection of the output. After
rendering, refresh its images in `docs/public/marketing/gallery/` with
`scripts/export-marketing-docs-images.sh` (`mise run marketing-docs-images`; the list is in the script). `mise run release`
does both (plus `llms.txt`) and commits the result before tagging.

Output goes to `rendered/` (ignored by git): one JPEG per case, `rendered/sets/` and
`rendered/batch/` for the batch manifests, `log.txt`, and `index.html`: a gallery (from
`gallery.html`, reading `results.js`) with the store sets as App Store strips, every case
grouped by topic with what it checks, size, render time, warnings and its JSON, and the
invalid files with their error messages. The filter argument also takes `sets`, `batch`,
`invalid` or a set name. A run without a filter empties `rendered/` first; a filtered run keeps
earlier output and overwrites only what it renders (`index.html` then lists only that run).

| Folder | Contents |
|---|---|
| `layouts/` | Layouts: centered hero, leading/trailing text, text only with a named footer font, rotated two/three phone fans, frameless pair, text only, iPad, landscape, off-canvas tilts, tiny text frames, Android 9:16, every anchor/pivot, panorama slides (phone and tablet) with devices split across slide edges. |
| `contents/` | Content files: minimal keys, every key, spans (weights, colors, opacity, kerning, named fonts and scale), newlines, truncation, backgrounds and gradients (linear, radial, scrim, hard stops), per-image bezels, corner radius, opacity/offsets, blank and extra slots, emoji, Arabic RTL, bidi, CJK, auto text color, tag overflow, other output sizes. |
| `sets/` | App Store style sets (batch manifests, 5 slides each): Inkwell (dark, English + Turkish), Pulse (colorful gradients, English + Arabic RTL), Lumen (a panorama: the gradients join across slides and each slide has a large phone in front with a smaller one behind on every slide boundary, half on each slide, using `layouts/panorama-phone-<n>.json` and, for the `ipad` target, `panorama-tablet-<n>.json`). Each renders iPhone 6.9" and 6.1", iPad 13" (named target `ipad`: tablet layout, bezel and screenshot) and Android phone 1080×1920. |
| `batch/` | Batch manifests (`marketing batch`): 3 locales (one RTL) × 3 sizes × 3 slides. |
| `invalid/` | Files that must be rejected (`layout-*` with `contents/minimal.json`, the others with `layouts/hero-center.json`). |
| `assets/` | Dummy screenshots, bezels, backgrounds and laurels. `iphone-bezels/` holds real iPhone and iPad frames: the iPhone cases, the sets' iPhone targets and the batch's Apple targets use them, each case in a different model and color. Android contents and targets keep the generic `bezel-phone.png` / `bezel-gold.png`; the iPad and landscape cases keep `bezel-tablet.png` / `bezel-landscape.png` (the iPad frames are landscape-only). `bezel-broken.png` has no screen area and `bezel-bad-corners.png` has only three corners on purpose, for `invalid/`. `angled/` holds iPhone frames seen at an angle, with the corners of their screen in the PNG (see its `CREDITS.md`). |

Which content is rendered with which layout (and extra options such as `--rtl`) is the
`CASES` list in `scripts/render-marketing-gallery.sh`.
