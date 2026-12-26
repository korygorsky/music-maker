#!/bin/zsh
# Checks the automatic mix on twelve reference songs, written as the sentences that make them: one per style
# and four of other sizes. Each should read within 1 of -14 LUFS, with its true peak under -1 dB.
#   mac/mix-check.sh [folder for WAVs] [--unmixed]
# Silent: nothing is played. Uses the recorded instruments already on this Mac and never downloads.
set -e
cd "$(dirname "$0")/Packages/LumoraStudio"
swift build -c release --product lumora-measure >/dev/null
M=.build/out/Products/Release/lumora-measure; OUT=$1; EXTRA=$2
[[ -n $OUT ]] && mkdir -p "$OUT"
C="D minor 7, two bars, into F major 7, into G"
run() { name=$1; shift; args=(); for s in "$@"; do args+=(--say "$s"); done
  [[ -n $OUT ]] && args+=(--wav "$OUT/$name.wav")
  r=$($M --cached-only --seconds 16 $EXTRA "${args[@]}" 2>&1 | grep -E "loudness|true peak|warning" | sed 's/ (highest sample.*, / (/;s/  */ /g' | tr '\n' ' '); echo "$name: $r"; }
run disco "make it disco" "$C" "add a bass" "add drums" "add an arp" "add a pad"
run house "make it house" "$C" "add a bass" "add drums" "add a pad"
run techno "make it techno" "$C" "add a bass" "add drums" "add an arp"
run funk "make it funk" "$C" "add a bass" "add drums" "add keys" "add a tambourine"
run lofi "make it lofi" "$C" "add a bass" "add drums" "add keys"
run pop "make it pop" "$C" "add a bass" "add drums" "add a pad" "add strings"
run hiphop "make it hiphop" "$C" "add a bass" "add drums" "add a clap"
run jazz "make it jazz" "$C" "add a bass" "add drums" "add keys"
run chords-alone "$C"
run chords-and-bass "$C" "add a bass"
run drums-and-bass "make it house" "$C" "add a bass" "add drums" "mute the chords"
run everything "make it disco" "$C" "add a bass" "add drums" "add an arp" "add a pad" "add keys" "add a tambourine" "add strings" "add a shaker"
