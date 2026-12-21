#!/bin/sh
# Makes the spoken commands the speech tests feed the recognizer, with the Mac's own text to speech. Writes files
# only; nothing is played out loud. Run from anywhere: Scripts/make-speech-fixtures.sh
set -e
cd "$(dirname "$0")/../Tests/LumoraInputTests/Audio"
make() {
  say -v Samantha -o "/tmp/lumora-$1.aiff" "$2"
  afconvert -f m4af -d aac -c 1 -r 127 "/tmp/lumora-$1.aiff" "$1.m4a"
  rm "/tmp/lumora-$1.aiff"
}
make speech-bassline "Bring in a bassline."
make speech-organ "Make it an organ with a Leslie and a phaser."
make speech-chords "Disco chords, D minor 7, into F major 7."
