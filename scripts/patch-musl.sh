#!/usr/bin/env bash
# Patches the resolved dependencies so they build with the Static Linux SDK (musl).
# PathKit and XcodeProj import Glibc and use GLOB_BRACE, which musl does not have.
#
# Usage: scripts/patch-musl.sh [scratch-path]   (default: .build)
# Resolves the packages first. Safe to run again on already patched checkouts.
# Used by .github/actions/build-linux and Docker/linux.sh.
set -euo pipefail

SCRATCH="${1:-.build}"
swift package resolve --scratch-path "$SCRATCH"

CHECKOUTS="$SCRATCH/checkouts"
chmod -R u+w "$CHECKOUTS/PathKit" "$CHECKOUTS/XcodeProj"
PATHKIT="$CHECKOUTS/PathKit/Sources/PathKit.swift"
PATH_EXTRAS="$CHECKOUTS/XcodeProj/Sources/XcodeProj/Extensions/Path+Extras.swift"

for file in "$PATHKIT" "$PATH_EXTRAS"; do
  if grep -q 'Glibc' "$file"; then
    sed -i 's/Glibc/Musl/g; s/GLOB_BRACE/0/g' "$file"
    if [ "$file" = "$PATH_EXTRAS" ]; then
      sed -i '1i import Musl' "$file"
    fi
  elif grep -q 'Musl' "$file"; then
    echo "Already patched for musl: $file"
  else
    echo "::error file=$file::No Glibc import left to patch; the musl patch needs updating for this dependency version." >&2
    exit 1
  fi
done
