# Linux environment for appitool: the same Swift toolchain image CI uses, plus the
# Static Linux SDK (musl) for fully static release binaries and the Swift SDK for
# WebAssembly (with binaryen's wasm-opt) for the marketing renderer's Wasm package.
#
#   docker build -t appitool-linux Docker
#   docker run --rm -v "$PWD":/src -v appitool-linux-build:/build appitool-linux test
#   docker run --rm -v "$PWD":/src -v appitool-linux-build:/build appitool-linux build
#   docker run --rm -v "$PWD":/src -v appitool-linux-build:/build appitool-linux wasm
#
# Keep SWIFT_VERSION and STATIC_SDK_SHA256 in sync with .github/workflows/tests.yml, and
# WASM_SDK_SHA256 with .github/workflows/release.yml.
ARG SWIFT_VERSION=6.4.3
FROM swift:${SWIFT_VERSION}-noble

ARG SWIFT_VERSION
ARG STATIC_SDK_SHA256=529e6982974de78793c8348c1459105a772f54b464a51edf074e5b9c4bfe7c73
ARG WASM_SDK_SHA256=5f24408dc9737ce4cb23b7e3ed4306cabfa02cc02f22ab260b14579b955d4b12

RUN apt-get update \
 && apt-get install -y --no-install-recommends curl ca-certificates zip unzip binaryen \
 && rm -rf /var/lib/apt/lists/*

# `swift sdk install` can abort while exiting (after "successfully installed") under
# Docker's emulation, so its exit code is ignored and the install is checked instead.
RUN curl -fsSL "https://download.swift.org/swift-${SWIFT_VERSION}-release/static-sdk/swift-${SWIFT_VERSION}-RELEASE/swift-${SWIFT_VERSION}-RELEASE_static-linux-0.1.0.artifactbundle.tar.gz" \
      -o /tmp/static-linux-sdk.artifactbundle.tar.gz \
 && echo "${STATIC_SDK_SHA256}  /tmp/static-linux-sdk.artifactbundle.tar.gz" | sha256sum -c - \
 && (swift sdk install /tmp/static-linux-sdk.artifactbundle.tar.gz || true) \
 && swift sdk list | grep -q static-linux \
 && rm -f /tmp/static-linux-sdk.artifactbundle.tar.gz

RUN curl -fsSL "https://download.swift.org/swift-${SWIFT_VERSION}-release/wasm-sdk/swift-${SWIFT_VERSION}-RELEASE/swift-${SWIFT_VERSION}-RELEASE_wasm.artifactbundle.tar.gz" \
      -o /tmp/wasm-sdk.artifactbundle.tar.gz \
 && echo "${WASM_SDK_SHA256}  /tmp/wasm-sdk.artifactbundle.tar.gz" | sha256sum -c - \
 && (swift sdk install /tmp/wasm-sdk.artifactbundle.tar.gz || true) \
 && swift sdk list | grep -q "_wasm$" \
 && rm -f /tmp/wasm-sdk.artifactbundle.tar.gz

COPY --chmod=755 linux.sh /usr/local/bin/appitool-linux
WORKDIR /src
ENTRYPOINT ["appitool-linux"]
CMD ["test"]
