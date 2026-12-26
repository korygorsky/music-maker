#!/bin/zsh
# Checks the automatic mix on twelve reference songs, written as the sentences that make them: one per style
# and four of other sizes. Each is rendered once, as the app plays it, and must read within 1 of -14 LUFS with
# its true peak under -1 dB and nothing clipped. Exits 1 if any doesn't.
#   mac/mix-check.sh [folder to keep the audio in]
# Silent: nothing is played. Uses the recorded instruments already on this Mac and never downloads.
set -eo pipefail
out=${1:+${1:A}}
cd "${0:A:h}/Packages/LumoraStudio"
swift build -c release --product lumora-measure >/dev/null
measure="$(swift build -c release --show-bin-path)/lumora-measure"
[[ -n $out ]] && mkdir -p -- "$out"

chords="D minor 7, two bars, into F major 7, into G"
failed=0
check() {
  local name=$1; shift
  local args=(--cached-only --seconds 16)
  for sentence in "$@"; do args+=(--say "$sentence"); done
  [[ -n $out ]] && args+=(--wav "$out/$name.wav")
  local report
  if ! report=$("$measure" "${args[@]}" 2>&1); then
    print -r -- "$name: couldn't be measured: $report"; failed=1; return
  fi
  local loudness=$(print -r -- "$report" | awk '/^loudness/ {print $2}')
  local peak=$(print -r -- "$report" | awk '/^true peak/ {print $3}')
  local clipped=$(print -r -- "$report" | sed -n 's/.*, \([0-9]*\) clipped.*/\1/p')
  local verdict=ok
  if ! awk -v l="$loudness" -v p="$peak" -v c="$clipped" 'BEGIN { exit !(l != "" && l >= -15 && l <= -13 && p < -1 && c == 0) }'; then
    verdict="OUTSIDE"; failed=1
  fi
  printf '%-16s %6s LUFS  peak %5s dB  %s clipped  %s\n' "$name" "$loudness" "$peak" "$clipped" "$verdict"
  print -r -- "$report" | grep '^warning' || true
}

check disco "make it disco" "$chords" "add a bass" "add drums" "add an arp" "add a pad"
check house "make it house" "$chords" "add a bass" "add drums" "add a pad"
check techno "make it techno" "$chords" "add a bass" "add drums" "add an arp"
check funk "make it funk" "$chords" "add a bass" "add drums" "add keys" "add a tambourine"
check lofi "make it lofi" "$chords" "add a bass" "add drums" "add keys"
check pop "make it pop" "$chords" "add a bass" "add drums" "add a pad" "add strings"
check hiphop "make it hiphop" "$chords" "add a bass" "add drums" "add a clap"
check jazz "make it jazz" "$chords" "add a bass" "add drums" "add keys"
check chords-alone "$chords"
check chords-and-bass "$chords" "add a bass"
check drums-and-bass "make it house" "$chords" "add a bass" "add drums" "mute the chords"
check everything "make it disco" "$chords" "add a bass" "add drums" "add an arp" "add a pad" "add keys" "add a tambourine" "add strings" "add a shaker"
exit $failed
