#!/usr/bin/env bash
# Renders every example content file in docs/public/marketing/examples/ with every layout
# in docs/public/marketing/layouts/ and every examples/*-layout.json, into
# .build/marketing-examples/ (ignored by git).
# Content files whose name ends with -rtl are rendered with --rtl. Batch manifests
# (examples/*-manifest.json) are rendered with `marketing batch` into .build/marketing-examples/<name>/.
#
# FONT picks the font (path or URL; default: Roboto from Google Fonts).
# FALLBACK_FONT adds a font for characters it lacks (default: Noto Naskh Arabic from
# Google Fonts, for the Arabic example). Set it to "" to use the system emoji font instead.
set -euo pipefail
cd "$(dirname "$0")/.."

FONT="${FONT:-https://raw.githubusercontent.com/google/fonts/6183fc0d26361f6ddfd6f6b7a736e1467c6d8a43/ofl/roboto/Roboto%5Bwdth,wght%5D.ttf}"
FALLBACK_FONT="${FALLBACK_FONT-https://raw.githubusercontent.com/google/fonts/066680e8c55ada1a8f9e8ec43970907db2595b7c/ofl/notonaskharabicui/NotoNaskhArabicUI%5Bwght%5D.ttf}"
fonts=(--font "$FONT")
[[ -n "$FALLBACK_FONT" ]] && fonts+=(--fallback-font "$FALLBACK_FONT")

swift build -c release --product appitool
BIN="$(swift build -c release --show-bin-path)/appitool"
EXAMPLES=docs/public/marketing/examples
OUTPUT=.build/marketing-examples
mkdir -p "$OUTPUT"

for content in "$EXAMPLES"/*.json; do
  [[ "$content" == *-layout.json || "$content" == *-manifest.json ]] && continue
  name="$(basename "$content" .json)"
  extra=("${fonts[@]}")
  [[ "$name" == *-rtl ]] && extra+=(--rtl)
  for layout in docs/public/marketing/layouts/*.json; do
    "$BIN" marketing render --layout "$layout" --content "$content" -o "$OUTPUT/$name-$(basename "$layout" .json).jpg" "${extra[@]}"
  done
  for layout in "$EXAMPLES"/*-layout.json; do
    "$BIN" marketing render --layout "$layout" --content "$content" -o "$OUTPUT/$name-$(basename "$layout" -layout.json).jpg" "${extra[@]}"
  done
done
for manifest in "$EXAMPLES"/*-manifest.json; do
  "$BIN" marketing batch -f "$manifest" -o "$OUTPUT/$(basename "$manifest" .json)"
done
echo "Rendered into $OUTPUT/"
