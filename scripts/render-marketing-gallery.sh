#!/usr/bin/env bash
# Renders everything in examples/marketing/ with a release build of appitool into
# examples/marketing/rendered/ (ignored by git):
#   - CASES below: one content file + one layout (+ extra render options) → <case>.jpg
#   - SETS below: App Store style sets (batch manifests in sets/) → rendered/sets/<set>/<locale>/...
#   - batch/*.json: batch manifests → rendered/batch/<manifest>/...
#   - invalid/*.json: must FAIL (invalid contents with hero-center, invalid layouts with minimal)
# Then writes rendered/results.js, read by rendered/index.html (copied from gallery.html), and
# rendered/log.txt with every command's full output.
#
# Fonts: Roboto (variable), Playfair Display Italic and Noto Naskh Arabic are downloaded once into .build/marketing-fonts/.
# The system's color emoji font and a CJK font are added as fallbacks when installed.
# Usage: scripts/render-marketing-gallery.sh [filter]   (case names, set names, "sets", "batch", "invalid")
# With a filter, earlier output is kept; log.txt and results.js (the HTML gallery) list only this run.
set -euo pipefail
cd "$(dirname "$0")/.."

FILTER="${1:-}"
ROOT=examples/marketing
OUT="$ROOT/rendered"
FONT_DIR=.build/marketing-fonts
ROBOTO_URL="https://raw.githubusercontent.com/google/fonts/6183fc0d26361f6ddfd6f6b7a736e1467c6d8a43/ofl/roboto/Roboto%5Bwdth,wght%5D.ttf"
PLAYFAIR_URL="https://raw.githubusercontent.com/google/fonts/6183fc0d26361f6ddfd6f6b7a736e1467c6d8a43/ofl/playfairdisplay/PlayfairDisplay-Italic%5Bwght%5D.ttf"
ARABIC_URL="https://raw.githubusercontent.com/google/fonts/066680e8c55ada1a8f9e8ec43970907db2595b7c/ofl/notonaskharabicui/NotoNaskhArabicUI%5Bwght%5D.ttf"

# Lines starting with "#" start a section. Cases:
#   name | content | layout | extra options (space separated, no spaces inside values) | what it checks
CASES=(
  "# Basics"
  "01-minimal|minimal|hero-center||Only width and height: every other key takes its default. Expected: a blank white image."
  "02-minimal-image|minimal-image|hero-center||One screenshot and nothing else: frameless on white."
  "03-hero|hero|hero-center||Typical hero slide: centered text, laurel tags, phone bezel with a drop shadow bleeding off the bottom."
  "04-classic-every-key|classic|classic-leading||Every content key written out (the template's shape), leading text, plain tags edge to edge, phone anchored to the bottom."
  "05-trailing-text|trailing|trailing-bottom-text||Phone on top with a colored glow; trailing-aligned text and leading-packed tags below it."
  "# Text and spans"
  "06-span-weights|spans-weights|text-only||All six weights in one header, and a weight change inside a word (variable font)."
  "07-span-colors-opacity|spans-colors|text-only||Per-span colors and opacity (100/70/40/15 %); laurels take the first span's color and opacity."
  "08-span-colors-text-color|spans-colors|text-only|--text-color #FF9F0A|Same content with --text-color: spans without a color turn orange, colored spans keep theirs."
  "09-kerning-across-colors|kerning|text-only|--text-color #FFFFFF|Color changes inside kerned pairs (WA·VE, AV·ATAR, T·ype, L·TA) keep their kerning: compare with the plain words below."
  "10-newlines|newlines|classic-leading||Forced line breaks in header, footer (spans) and a two-line tag."
  "11-long-text-truncated|long-text|tight-text||Text far too long for tiny frames: shrinks to min_size, then is cut with an ellipsis; tags that don't fit are dropped (warnings)."
  "27-tags-overflow|tags-overflow|classic-leading||Eleven tags (one empty): the empty one is skipped, the ones that don't fit are dropped (warning)."
  "28-short-hex|short-hex|classic-leading||3-digit hex colors (#FFF, #F00, #0F0, #09F)."
  "47-named-fonts|named-fonts|text-only-accent|--named-font accent=$FONT_DIR/PlayfairDisplay-Italic.ttf|Another font for single words (one word larger with scale), a big number, and a footer whose layout font is the named one, with one word back in the main font."
  "39-static-font-weights|spans-weights|text-only|--font /System/Library/Fonts/Supplemental/Arial.ttf|A static font can't draw other weights: everything in Arial's one weight, with a warning."
  "# Images and devices"
  "14-two-phones-per-image-bezel|two-phones|two-phones-rotated||Two tilted phones: the content bezel (iPhone 17 Pro Max) and a per-image iPhone Air gold bezel; the front phone shadows the back one."
  "15-three-phones-mixed-frames|three-phones|three-phones-fan||Fan of three: default bezel, a per-image iPhone 17 Pro bezel, and frameless with corner_radius (front, drawn last)."
  "16-frameless-corners|frameless|frameless-pair||Frameless screenshots with corner_radius 80 (left) and 0 (right), soft shadows."
  "17-opacity-offsets|opacity-offsets|two-phones-rotated||Image opacity 0.4 with offsets (40, -60) and (-30, 120); the faded phone's shadow fades with it."
  "18-blank-slot|blank-slot|three-phones-fan||Empty path in the middle slot: nothing drawn there, no bezel either."
  "19-extra-images-warn|extra-images|hero-center||Three images for a one-slot layout: only the first is drawn (warning)."
  "31-bleed-tilted|bleed|bleed-tilted||Strong tilts (25°, -30° around a corner) running off the canvas, pink offset shadow."
  "32-anchors-pivots|anchors|anchor-grid||Every image anchor and rotation pivot not used elsewhere, on small frameless tiles."
  "46-angled-frames|angled|two-phones-angled||Two iPhone frames seen at an angle (corners in the PNG): the screenshots follow the perspective, no gap at the frame, shadows follow the outline."
  "# Backgrounds and gradients"
  "12-bg-image-cover|bg-night|hero-center||Large background image covering the canvas at opacity 0.85 over bg_color."
  "13-bg-small-positioned|bg-checker|classic-leading||400×300 background scaled up to cover, anchored bottom right with offsets, opacity 0.6 over red."
  "26-light-gradient|sunrise|hero-center||Light background image: dark text is picked automatically; laurels follow the tag color."
  "25-auto-text-color|auto-color|trailing-bottom-text||No text color anywhere: each text picks dark or light from the pixels behind it (white top, black bottom)."
  "40-gradient-linear|gradient-linear|hero-center||Linear gradient, angle 160, three stops (the last at opacity 0.8)."
  "41-gradient-radial|gradient-radial|hero-center||Radial glow behind the phone: center (0.5, 0.62), radius 0.45."
  "42-gradient-scrim-above-image|gradient-scrim|trailing-bottom-text||layer above_image: a black-to-transparent scrim over a background image keeps the text readable."
  "43-gradient-below-image|gradient-below-image|classic-leading|--text-color #1C1C1E|layer below_image: a rainbow gradient shows through a background image at opacity 0.35 (fixed dark text: the busy area defeats the automatic color)."
  "44-gradient-hard-stops|gradient-hard-stops|text-only||Equal stop positions make hard edges: three diagonal bands."
  "45-gradient-dark-no-banding|gradient-dark-banding|text-only||Slow dark gradient (#111114 → #1C1C22): dithered, so no visible bands."
  "# Languages and scripts"
  "20-emoji|emoji|text-only||Color emoji: presentation, ZWJ family, skin tone, flags, keycap, emoji inside faded spans."
  "21-arabic-rtl|arabic|classic-leading|--rtl|Arabic with --rtl: joining across a color change mid-word, numbers and a Latin word inside."
  "22-arabic-rtl-centered|arabic|hero-center|--rtl|Same Arabic content centered; laurel tags in right-to-left order."
  "23-bidi-ltr|bidi|classic-leading||Left-to-right paragraph with an Arabic phrase inside (simplified bidi)."
  "24-cjk|cjk|text-only||Chinese: lines break between ideographs, never before closing punctuation."
  "# Sizes, devices and quality"
  "29-tablet|tablet|tablet-portrait||iPad canvas (2048×2732) with a tablet screenshot and bezel."
  "30-landscape|landscape|landscape||Landscape canvas (2796×1290), text on the left, tilted landscape device on the right."
  "33-android|android|android-phone||Google Play phone canvas (1080×1920)."
  "34-hero-1320x2868|hero-1320x2868|hero-center||The hero content at 1320×2868 (iPhone 6.9\"): the layout scales uniformly."
  "35-hero-1242x2208|hero-1242x2208|hero-center||The hero content at 1242×2208 (iPhone 5.5\", wider aspect)."
  "36-hero-1080x1920|hero-1080x1920|hero-center||The hero content at 1080×1920 with an iPhone layout (aspect mismatch)."
  "37-hero-on-android-layout|hero|android-phone||The 1290×2796 hero content with the 1080×1920 Android layout."
  "38-low-quality|hero|hero-center|--quality 0.3|JPEG quality 0.3: much smaller file, visible artifacts."
)

# App Store style sets (sets/<file>.json): file | app name | subtitle | icon color | description
# Every set renders iPhone 6.9" (1320x2868) and 6.1" (1179x2556, required), iPad 13" (2048x2732, required
# for iPad apps; named target "ipad" with a tablet layout, bezel and screenshot) and Android phone
# (1080x1920; Google allows at most 2:1, so the iPhone sizes can't be reused there).
SETS=(
  "inkwell|Inkwell|Notes & Journal|#5B3E9E|Dark premium set: gradients per slide, gold accents with spans, laurels, a per-image gold bezel, frameless cards and a radial glow. English and Turkish."
  "pulse|Pulse|Habit Tracker|#FF6B6B|Colorful set: a different gradient on every slide and white text. English and Arabic (right-to-left, Arabic fallback font)."
  "lumen-panorama|Lumen|Photo Editor|#E0475B|Panorama: each slide's gradient runs from one sunset color to the next (angle 90), each slide has a large phone (iPad: a tablet) in front, and a smaller tilted one sits behind on every slide boundary, half on each slide, so side by side backgrounds and devices join into one."
)

matches() { [[ -z "$FILTER" || "$1" == *"$FILTER"* ]]; }

swift build -c release --product appitool
BIN="$(swift build -c release --show-bin-path)/appitool"

mkdir -p "$FONT_DIR"
[[ -s "$FONT_DIR/Roboto.ttf" ]] || curl -fsSL "$ROBOTO_URL" -o "$FONT_DIR/Roboto.ttf"
[[ -s "$FONT_DIR/PlayfairDisplay-Italic.ttf" ]] || curl -fsSL "$PLAYFAIR_URL" -o "$FONT_DIR/PlayfairDisplay-Italic.ttf"
[[ -s "$FONT_DIR/NotoNaskhArabicUI.ttf" ]] || curl -fsSL "$ARABIC_URL" -o "$FONT_DIR/NotoNaskhArabicUI.ttf"
fallbacks=(--fallback-font "$FONT_DIR/NotoNaskhArabicUI.ttf")
for font in "/System/Library/Fonts/Hiragino Sans GB.ttc" /usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc; do
  [[ -f "$font" ]] && { fallbacks+=(--fallback-font "$font"); break; }
done
for font in "/System/Library/Fonts/Apple Color Emoji.ttc" /usr/share/fonts/truetype/noto/NotoColorEmoji.ttf; do
  [[ -f "$font" ]] && { fallbacks+=(--fallback-font "$font"); break; }
done

# A full run starts from an empty folder; a filtered run only overwrites what it renders, so
# earlier output (e.g. the images export-marketing-docs-images.sh reads) stays.
if [[ -z "$FILTER" ]]; then rm -rf "$OUT"; fi
mkdir -p "$OUT"
LOG="$OUT/log.txt"
: > "$LOG"
failures=0

# --- Helpers ---------------------------------------------------------------------------

plain() { sed $'s/\x1b\\[[0-9;]*m//g' | tr -d '\r'; }               # strips ANSI colors
warnings() { echo "$1" | plain | grep '🟡' | sed 's/^🟡 *//' || true; }
last_error() { echo "$1" | plain | grep -v '🔄' | grep -v '^[[:space:]]*$' | tail -n 1 || true; }
now_ms() { perl -MTime::HiRes=time -e 'printf "%d", time * 1000'; }
# stdin → a JavaScript string literal.
js_str() { sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | awk 'BEGIN { ORS = ""; print "\"" } NR > 1 { print "\\n" } { print } END { print "\"" }'; }
# stdin lines → a JavaScript array of strings.
js_list() {
  local items=() line
  while IFS= read -r line; do [[ -n "$line" ]] && items+=("$(printf '%s' "$line" | js_str)"); done
  local IFS=,
  printf '[%s]' "${items[*]-}"
}
json_number() { grep -m 1 -o "\"$2\": *[0-9]*" "$1" | grep -o '[0-9]*$' || echo 0; }
file_bytes() { [[ -f "$1" ]] && wc -c < "$1" | tr -d ' ' || echo 0; }

cases_js=()
sets_js=()
invalid_js=()
section=""
total_started=$(now_ms)

# --- Cases -----------------------------------------------------------------------------

for entry in "${CASES[@]}"; do
  if [[ "$entry" == "# "* ]]; then section="${entry#\# }"; continue; fi
  IFS='|' read -r name content layout extra description <<< "$entry"
  matches "$name" || continue
  read -r -a options <<< "$extra"
  font=(--font "$FONT_DIR/Roboto.ttf")
  status=ok
  output=""
  ms=0
  if [[ " $extra " == *" --font "* ]]; then
    font=()
    [[ -f "${options[1]}" ]] || { status=skipped; output="Skipped: ${options[1]} is not installed."; }
  fi
  if [[ "$status" == ok ]]; then
    started=$(now_ms)
    if output=$("$BIN" marketing render --layout "$ROOT/layouts/$layout.json" --content "$ROOT/contents/$content.json" \
        -o "$OUT/$name.jpg" ${font[@]+"${font[@]}"} "${fallbacks[@]}" ${options[@]+"${options[@]}"} 2>&1); then
      ms=$(( $(now_ms) - started ))
      echo "ok   $name (${ms} ms)"
      warnings "$output" | sed 's/^/     🟡 /'
    else
      ms=$(( $(now_ms) - started ))
      status=failed
      echo "FAIL $name"; echo "$output" | plain | sed 's/^/     /'; failures=$((failures + 1))
    fi
  else
    echo "skip $name ($output)"
  fi
  { echo "== $name: contents/$content.json + layouts/$layout.json $extra"; echo "$output" | plain; } >> "$LOG"
  error=""
  [[ "$status" != ok ]] && error="$(last_error "$output")"
  cases_js+=("{section: $(printf '%s' "$section" | js_str), name: $(printf '%s' "$name" | js_str),
    content: $(printf '%s' "contents/$content.json" | js_str), layout: $(printf '%s' "layouts/$layout.json" | js_str),
    options: $(printf '%s' "$extra" | js_str), description: $(printf '%s' "$description" | js_str),
    status: \"$status\", ms: $ms, bytes: $(file_bytes "$OUT/$name.jpg"),
    width: $(json_number "$ROOT/contents/$content.json" width), height: $(json_number "$ROOT/contents/$content.json" height),
    image: $(printf '%s' "$name.jpg" | js_str), warnings: $(warnings "$output" | js_list), error: $(printf '%s' "$error" | js_str),
    contentJSON: $(js_str < "$ROOT/contents/$content.json"), layoutJSON: $(js_str < "$ROOT/layouts/$layout.json")}")
done

# --- Store sets and batch manifests ----------------------------------------------------

# kind | manifest | output folder | name | title | subtitle | color | description
run_batch() {
  local kind="$1" manifest="$2" folder="$3" name="$4" title="$5" subtitle="$6" color="$7" description="$8"
  local status=ok started ms output images=()
  started=$(now_ms)
  if output=$("$BIN" marketing batch -f "$manifest" -o "$OUT/$folder" 2>&1); then
    ms=$(( $(now_ms) - started ))
  else
    ms=$(( $(now_ms) - started )); status=failed; failures=$((failures + 1))
  fi
  while IFS= read -r image; do images+=("${image#"$OUT"/}"); done < <(find "$OUT/$folder" -name '*.jpg' 2>/dev/null | sort)
  if [[ "$status" == ok ]]; then
    echo "ok   $folder (${#images[@]} images, ${ms} ms)"
    warnings "$output" | sed 's/^/     🟡 /'
  else
    echo "FAIL $folder"; echo "$output" | plain | sed 's/^/     /'
  fi
  { echo "== $folder ($manifest)"; echo "$output" | plain; } >> "$LOG"
  local error=""
  [[ "$status" != ok ]] && error="$(last_error "$output")"
  sets_js+=("{kind: \"$kind\", name: $(printf '%s' "$name" | js_str), title: $(printf '%s' "$title" | js_str),
    subtitle: $(printf '%s' "$subtitle" | js_str), color: $(printf '%s' "$color" | js_str),
    description: $(printf '%s' "$description" | js_str), manifest: $(printf '%s' "${manifest#"$ROOT"/}" | js_str),
    status: \"$status\", ms: $ms, warnings: $(warnings "$output" | js_list), error: $(printf '%s' "$error" | js_str),
    images: $(printf '%s\n' ${images[@]+"${images[@]}"} | js_list), manifestJSON: $(js_str < "$manifest")}")
}

for entry in "${SETS[@]}"; do
  IFS='|' read -r file title subtitle color description <<< "$entry"
  matches "sets/$file" || continue
  run_batch set "$ROOT/sets/$file.json" "sets/$file" "$file" "$title" "$subtitle" "$color" "$description"
done
for manifest in "$ROOT"/batch/*.json; do
  name="$(basename "$manifest" .json)"
  matches "batch/$name" || continue
  run_batch batch "$manifest" "batch/$name" "$name" "$name" "Batch manifest" "#52525B" \
    "Every locale × target × slide of batch/$name.json, with {locale} substituted and per-locale render settings (ar: right-to-left, Arabic font; tr: gradient background)."
done

# --- Invalid files ---------------------------------------------------------------------

for file in "$ROOT"/invalid/*.json; do
  name="$(basename "$file" .json)"
  matches "invalid/$name" || continue
  if [[ "$name" == layout-* ]]; then
    arguments=(--layout "$file" --content "$ROOT/contents/minimal.json")
  else
    arguments=(--layout "$ROOT/layouts/hero-center.json" --content "$file")
  fi
  if output=$("$BIN" marketing render "${arguments[@]}" -o "$OUT/invalid-$name.jpg" --font "$FONT_DIR/Roboto.ttf" 2>&1); then
    status=accepted
    echo "FAIL invalid/$name was accepted"; failures=$((failures + 1))
  else
    status=rejected
    echo "ok   invalid/$name rejected: $(last_error "$output")"
  fi
  { echo "== invalid/$name"; echo "$output" | plain; } >> "$LOG"
  invalid_js+=("{name: $(printf '%s' "$name" | js_str), file: $(printf '%s' "invalid/$name.json" | js_str), status: \"$status\",
    message: $(last_error "$output" | js_str), json: $(js_str < "$file")}")
done

# --- Gallery ---------------------------------------------------------------------------

join() { local IFS=,; printf '%s' "${*-}"; }
{
  echo "window.GALLERY = {"
  echo "  generated: $(date '+%Y-%m-%d %H:%M:%S' | js_str),"
  echo "  version: $("$BIN" --version 2>/dev/null | plain | js_str),"
  echo "  platform: $(uname -sm | js_str),"
  echo "  fonts: $(printf '%s\n' "$FONT_DIR/Roboto.ttf" "${fallbacks[@]}" | grep -v '^--' | js_list),"
  echo "  filter: $(printf '%s' "$FILTER" | js_str),"
  echo "  totalMs: $(( $(now_ms) - total_started )),"
  echo "  failures: $failures,"
  echo "  cases: [$(join ${cases_js[@]+"${cases_js[@]}"})],"
  echo "  sets: [$(join ${sets_js[@]+"${sets_js[@]}"})],"
  echo "  invalid: [$(join ${invalid_js[@]+"${invalid_js[@]}"})]"
  echo "};"
} > "$OUT/results.js"
cp "$ROOT/gallery.html" "$OUT/index.html"

echo "Rendered into $OUT/ (open $OUT/index.html)"
if (( failures > 0 )); then
  echo "$failures failure(s)"
  exit 1
fi
