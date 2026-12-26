#!/bin/zsh
# The gate for every change: all six packages' tests, then the app build. ./test.sh [--no-build]
# Stops at the first failure. Makes no sound, opens no mic and calls no network service.
set -euo pipefail
cd "${0:A:h}"
for package in Core Intent Audio Input Visuals Studio; do
  echo "== Lumora$package"
  log=$(mktemp)
  if (cd "Packages/Lumora$package" && env -u LUMORA_LIVE swift test --quiet >"$log" 2>&1); then
    grep "Test run with" "$log" || tail -n 3 "$log"
    rm -f "$log"
  else
    tail -n 80 "$log"
    echo "== Lumora$package failed" >&2
    exit 1
  fi
done
if [[ "${1:-}" != "--no-build" ]]; then
  echo "== app build"
  ./build.sh
fi
echo "== all passed"
