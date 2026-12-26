#!/bin/zsh
# Builds Lumora: ./build.sh [Debug | Release]. It ends up in build/Build/Products/<configuration>.
# The certificate goes in by its hash: Xcode 27 rejects the name "Apple Development" here.
set -euo pipefail
cd "${0:A:h}"
identity="${LUMORA_SIGNING_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')}"
configuration="${1:-Debug}"
[[ "$configuration" == (Debug|Release) ]] || { echo "usage: build.sh [Debug | Release]" >&2; exit 64; }
xcodegen generate --quiet
xcodebuild -project Lumora.xcodeproj -scheme Lumora -configuration "$configuration" -derivedDataPath build -quiet build \
  LUMORA_SIGNING_IDENTITY="$identity"
