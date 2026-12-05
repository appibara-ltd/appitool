# Linux environment for appitool: the same Swift toolchain image CI uses, plus the
# Static Linux SDK (musl) for fully static release binaries.
#
#   docker build -t appitool-linux Docker
#   docker run --rm -v "$PWD":/src -v appitool-linux-build:/build appitool-linux test
#   docker run --rm -v "$PWD":/src -v appitool-linux-build:/build appitool-linux build
#
# Keep SWIFT_VERSION and STATIC_SDK_SHA256 in sync with .github/workflows/tests.yml.
ARG SWIFT_VERSION=6.4.3
FROM swift:${SWIFT_VERSION}-noble

ARG SWIFT_VERSION
ARG STATIC_SDK_SHA256=529e6982974de78793c8348c1459105a772f54b464a51edf074e5b9c4bfe7c73

RUN apt-get update \
 && apt-get install -y --no-install-recommends curl ca-certificates zip unzip \
 && rm -rf /var/lib/apt/lists/*

# `swift sdk install` can abort while exiting (after "successfully installed") under
# Docker's emulation, so its exit code is ignored and the install is checked instead.
RUN curl -fsSL "https://download.swift.org/swift-${SWIFT_VERSION}-release/static-sdk/swift-${SWIFT_VERSION}-RELEASE/swift-${SWIFT_VERSION}-RELEASE_static-linux-0.1.0.artifactbundle.tar.gz" \
      -o /tmp/static-linux-sdk.artifactbundle.tar.gz \
 && echo "${STATIC_SDK_SHA256}  /tmp/static-linux-sdk.artifactbundle.tar.gz" | sha256sum -c - \
 && (swift sdk install /tmp/static-linux-sdk.artifactbundle.tar.gz || true) \
 && swift sdk list | grep -q static-linux \
 && rm -f /tmp/static-linux-sdk.artifactbundle.tar.gz

COPY --chmod=755 linux.sh /usr/local/bin/appitool-linux
WORKDIR /src
ENTRYPOINT ["appitool-linux"]
CMD ["test"]
