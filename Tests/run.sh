#!/bin/zsh
# Compiles the shared code together with Tests/main.swift and runs the checks on this Mac.
# No network, no real keys: all responses are the sample payloads from the providers' documentation.
set -e
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
cd "$(dirname "$0")/.."
# The logo catalog belongs to both targets in the project itself: Xcode ignores symlinked asset catalogs.
diff -r -x ProviderLogos.xcassets AILimits/Shared AILimitsWidget/Shared || { echo "AILimits/Shared and AILimitsWidget/Shared differ"; exit 1 }
out=$(mktemp -d); trap 'rm -rf "$out"' EXIT
xcrun swiftc -swift-version 5 -default-isolation MainActor -enable-upcoming-feature MemberImportVisibility \
  -enable-upcoming-feature NonisolatedNonsendingByDefault -enable-upcoming-feature InferIsolatedConformances \
  -target arm64-apple-macos26.0 AILimits/Shared/*.swift Tests/main.swift -o "$out/checks"
"$out/checks"
