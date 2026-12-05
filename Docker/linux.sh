#!/usr/bin/env bash
# Entry point of the appitool-linux image (see Docker/Dockerfile).
#
# /src is the repository, mounted from the host. Build products go to /build, a Docker
# volume, so the host's .build (macOS) is never touched. Tests and the static build use
# separate folders there: the static build patches its dependency checkouts for musl,
# which would break the glibc test build.
#
#   test [swift test options]   Run the test suite (glibc), e.g. `test --filter MarketingRendererTests`.
#   build                       Build the static (musl) release binary like CI and copy it to
#                               .build/linux/appitool-<arch> in the repository.
#   shell                       Open a shell in the container.
set -euo pipefail

ARCH="$(uname -m)"
command="${1:-test}"
[ "$#" -gt 0 ] && shift

case "$command" in
  test)
    swift --version
    swift test --scratch-path /build/glibc "$@"
    ;;
  build)
    swift --version
    SCRATCH=/build/musl
    SDK="${ARCH}-swift-linux-musl"
    bash scripts/patch-musl.sh "$SCRATCH"
    swift build -c release --swift-sdk "$SDK" --scratch-path "$SCRATCH" "$@"
    BIN_PATH="$(swift build -c release --swift-sdk "$SDK" --scratch-path "$SCRATCH" --show-bin-path)/appitool"
    strip -s "$BIN_PATH"
    mkdir -p .build/linux
    cp "$BIN_PATH" ".build/linux/appitool-${ARCH}"
    echo "Static binary: .build/linux/appitool-${ARCH} ($(du -h "$BIN_PATH" | cut -f1))"
    ;;
  shell)
    exec bash "$@"
    ;;
  *)
    echo "Unknown command '$command'. Use test, build or shell." >&2
    exit 64
    ;;
esac
