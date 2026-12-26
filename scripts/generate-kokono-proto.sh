#!/usr/bin/env bash
# Regenerates Sources/appitool/Generated/kokono.pb.swift from scripts/protos/kokono.proto.
#
# Requirements: protoc and protoc-gen-swift, not newer than the swift-protobuf version in Package.resolved.
#   brew install protobuf swift-protobuf
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/Sources/appitool/Generated"

mkdir -p "$OUT"
protoc --proto_path="$ROOT/scripts/protos" --swift_opt=Visibility=Internal --swift_out="$OUT" kokono.proto
echo "Generated $OUT/kokono.pb.swift"
