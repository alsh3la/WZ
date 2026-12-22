#!/bin/bash
# Checks the Drop protocol in FileManager/DropTransfer.swift (needs a Mac with Xcode, takes under a minute).
# It compiles that file by itself for macOS, so no pods and no app build.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
swiftc -swift-version 5 -suppress-warnings -target "$(uname -m)-apple-macos15.0" \
  "$here/../../FileManager/DropTransfer.swift" "$here/main.swift" -o "$out/protocol-tests"
"$out/protocol-tests" "$here/protocol-vectors.json"
