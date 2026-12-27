#!/usr/bin/env bash
# Copies a selection of examples/marketing/rendered/ (made by render-marketing-gallery.sh) into
# docs/public/marketing/gallery/ as small JPEGs for the Gallery section of
# docs/commands/marketing.md. The longer side becomes 1170 px (2× a 585 px CSS image).
# Uses macOS `sips`. Run render-marketing-gallery.sh first.
# Usage: scripts/export-marketing-docs-images.sh
set -euo pipefail
cd "$(dirname "$0")/.."

SRC=examples/marketing/rendered
DEST=docs/public/marketing/gallery
MAX_SIDE=1170
QUALITY=72

# source (relative to rendered/) | file name in docs/public/marketing/gallery/
IMAGES=()
for slide in 01-hero 02-organize 03-sync 04-focus 05-loved; do
  IMAGES+=("sets/inkwell/en-US/iphone-69/$slide.jpg|inkwell-$slide.jpg")
done
for slide in 01-hero 02-streaks 03-insights 04-together 05-free; do
  IMAGES+=("sets/pulse/ar/iphone-69/$slide.jpg|pulse-ar-$slide.jpg")
done
for slide in 01-hero 02-presets 03-compare 04-batch 05-pro; do
  IMAGES+=("sets/lumen-panorama/en-US/iphone-69/$slide.jpg|lumen-$slide.jpg")
done
for target in iphone-69 iphone-61 ipad-pro-129 android-phone; do
  IMAGES+=("sets/inkwell/en-US/$target/01-hero.jpg|targets-$target.jpg")
done
for name in 03-hero 04-classic-every-key 07-span-colors-opacity 47-named-fonts 14-two-phones-per-image-bezel 46-angled-frames \
  15-three-phones-mixed-frames 16-frameless-corners 31-bleed-tilted 21-arabic-rtl 24-cjk 20-emoji \
  40-gradient-linear 41-gradient-radial 42-gradient-scrim-above-image 44-gradient-hard-stops \
  29-tablet 30-landscape; do
  IMAGES+=("$name.jpg|case-$name.jpg")
done

missing=0
for entry in "${IMAGES[@]}"; do
  [[ -f "$SRC/${entry%%|*}" ]] || { echo "Missing: $SRC/${entry%%|*}" >&2; missing=1; }
done
if (( missing )); then
  echo "Run scripts/render-marketing-gallery.sh (mise run marketing-gallery) first." >&2
  exit 1
fi

mkdir -p "$DEST"
rm -f "$DEST"/*.jpg
for entry in "${IMAGES[@]}"; do
  sips --resampleHeightWidthMax "$MAX_SIDE" -s format jpeg -s formatOptions "$QUALITY" \
    "$SRC/${entry%%|*}" --out "$DEST/${entry#*|}" >/dev/null
done
echo "Wrote ${#IMAGES[@]} images to $DEST ($(du -sh "$DEST" | cut -f1))."
