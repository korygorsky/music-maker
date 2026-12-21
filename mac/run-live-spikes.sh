#!/bin/zsh
# Runs the two spikes that need a person at the Mac: the screen unlocked, the speakers on (about half
# volume), and someone to click Allow when macOS asks for the microphone the first time.
# Music plays out of the speakers for about two minutes, with a voice saying commands over it.
# Results are written to $1 (default: ./spike-results).
set -euo pipefail
cd "${0:A:h}"
out="${${1:-spike-results}:A}"
mkdir -p "$out"
(cd .. && npm run build --silent)
xcodegen generate --quiet
# By hash: Xcode 27 rejects the name "Apple Development" here, asking for a "Mac Development" certificate.
identity="${LUMORA_SIGNING_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')}"
xcodebuild -project Lumora.xcodeproj -scheme Lumora -configuration Debug -derivedDataPath build -quiet build \
  CODE_SIGN_IDENTITY="$identity"
app=build/Build/Products/Debug/Lumora.app
# A run that hangs (voice processing can, with the mic and speakers on different devices) is stopped,
# so the music never plays on for long.
run() {
  local limit=$1; shift
  ( sleep "$limit"; pkill -f "Lumora.app/Contents/MacOS/Lumora" ) &
  local watchdog=$!
  open -n -W "$app" --args --bundled "$@" || true
  kill "$watchdog" 2>/dev/null || true
}
[[ "${SKIP_ECHO:-}" == 1 ]] || run 150 --echo-test "$out/echo.json"
[[ "${SKIP_SPEECH:-}" == 1 ]] || run 180 --speech-test "$out/speech.json"
echo "Results: $out/echo.json, $out/speech.json (and the recorded bleed in $out/echo.music-bleed.caf)"
