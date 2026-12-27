#!/usr/bin/env bash
# Builds MarketingRendererWeb (MarketingRenderer as WebAssembly + JavaScript glue) with
# JavaScriptKit's PackageToJS plugin and packages it as appitool-marketing-wasm.tar.gz.
#
#   scripts/build-marketing-wasm.sh <version> [output dir] [scratch path]
#
# Needs the Swift SDK for WebAssembly of the toolchain's exact version (override the id with
# SWIFT_WASM_SDK) and wasm-opt (binaryen), which strips debug info and optimizes for speed.
set -euo pipefail

VERSION="${1:?usage: build-marketing-wasm.sh <version> [output dir] [scratch path]}"
OUT="${2:-.build/marketing-wasm}"
SCRATCH="${3:-.build}"

SWIFT_VERSION="$(swift --version 2>&1 | sed -n 's/.*Swift version \([0-9.]*\).*/\1/p' | head -1)"
SDK="${SWIFT_WASM_SDK:-swift-${SWIFT_VERSION}-RELEASE_wasm}"
if ! swift sdk list | grep -qx "$SDK"; then
  echo "error: Swift SDK '$SDK' is not installed (swift sdk list)." >&2
  exit 1
fi
if ! command -v wasm-opt > /dev/null; then
  echo "error: wasm-opt (binaryen) is required; without it the module is several times larger." >&2
  exit 1
fi

swift package --scratch-path "$SCRATCH" --swift-sdk "$SDK" \
  js --product MarketingRendererWeb -c release --package-name appitool-marketing --no-optimize

PACKAGE="$SCRATCH/plugins/PackageToJS/outputs/Package"
mkdir -p "$OUT"
rm -rf "${OUT:?}/appitool-marketing"
cp -R "$PACKAGE" "$OUT/appitool-marketing"
# PackageToJS only optimizes for size (-Os): optimize for speed here instead.
wasm-opt -O3 --strip-debug "$PACKAGE/MarketingRendererWeb.wasm" -o "$OUT/appitool-marketing/MarketingRendererWeb.wasm"
# PackageToJS writes version 0.0.0; use the release version.
sed "s/\"version\": \"0.0.0\"/\"version\": \"${VERSION}\"/" "$PACKAGE/package.json" > "$OUT/appitool-marketing/package.json"
tar -cf - -C "$OUT" appitool-marketing | gzip -9 > "$OUT/appitool-marketing-wasm.tar.gz"
echo "WebAssembly package: $OUT/appitool-marketing-wasm.tar.gz ($(du -h "$OUT/appitool-marketing/MarketingRendererWeb.wasm" | cut -f1) module)"
