#!/bin/zsh
# Builds a Mac app: ./build.sh [Lumora | LumoraWeb] [Debug | Release]. It ends up in build/Build/Products/<configuration>.
# The certificate goes in by its hash: Xcode 27 rejects the name "Apple Development" here.
set -euo pipefail
cd "${0:A:h}"
identity="${LUMORA_SIGNING_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')}"
xcodegen generate --quiet
xcodebuild -project Lumora.xcodeproj -scheme "${1:-Lumora}" -configuration "${2:-Debug}" -derivedDataPath build -quiet build \
  LUMORA_SIGNING_IDENTITY="$identity"
