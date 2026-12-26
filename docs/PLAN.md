# Lumora: plan

Rebuild of the "producing a music track using only our voice" demo
(source: `tvdl-x-media-1080p.mp4`, 1:50, filmed in a living room with a projector).

## What the video shows

| Moment | What they say | What the app does |
|---|---|---|
| 0:00 | "We want some chords… kind of disco-y… D minor 7, 2 bars, into F major 7, into G… synth" | `compose.generate_harmony`, `compose.set_style: disco`, `compose.set_progression ["Dm7","Fmaj7","G"]`, BPM 122 |
| 0:10 | "More like an organ sound, with a Leslie and a phaser" | swaps the chord instrument, adds Leslie + phaser FX |
| 0:22 | "Bring in a bass line" / "Make the bassline more live" | `compose.generate_bassline`, then a looser, humanized pattern |
| 0:28 | "Classic house piano" | adds an M1-style house piano part |
| 0:35 | "Arpeggiator… sparkling on top of everything" | adds a high, delayed arp |
| 0:44 | "Bring in a tambourine" | adds percussion |
| 0:46 | "I want to put in a lead line, I'll sing it to you" | records the sung melody, shows `LIVE_NOTE_TRANSCRIPTION` HUD (note, Hz, MIDI, velocity, duration, beat, cents) and emits `vocal.transcribe_notes` |
| 1:10 | "Go live drums" | swaps the drum kit to a live, humanized kit |
| 1:16 | "Change it to a female vocal" | the sung line turns into a sung vocal with their words |

On screen the whole time: a `JSON_STREAM` overlay of each `voice.prompt` → `transcript` → `intent`,
and a projected 3D tunnel visualizer (pink/magenta, glowing rings that pulse, note blocks flying down a lane).

Their stack was Google Antigravity + "Gemini Helium". This rebuild was first a web app (Web Speech, Tone.js,
Three.js) and is now a native Mac app; the web app was removed on 2026-12-22 (`03a3162` is the last commit that
has it). The Mac app uses:

- **Speech in:** SpeechAnalyzer on this Mac, hands-free or push-to-talk, plus a text box.
- **Understanding:** Claude, through App Attest, turns each sentence into song edits with structured output. When
  Claude can't be reached it falls back to an offline rule parser so the app still works.
- **Sound:** AVAudioEngine: recorded samples for the acoustic-style instruments, synths for the rest.
- **Singing → notes:** YIN pitch tracking on the mic, quantized to the song's 1/16 grid.
- **Vocal:** a formant "singer" that sings the recorded melody on vowels taken from the words you sang
  (captured by speech recognition while you sing). It is a synth voice, not a realistic human voice.
- **Visuals:** a Metal tunnel with bloom, reactive to the kick and to every note played.

## Architecture

```
mic ─► speech recognition ─► sentence ─► Claude ─► ops ─► applyOps(song) ─► engine
                                  └────► offline rules (on failure) ┘         │
mic ─► YIN pitch ─► note segmenter ─► quantizer ─► melody take ─► lead / vocal track
                                                                              ▼
                                        16th-step scheduler on the audio clock ─► instruments ─► headphones
                                                              └──► played notes ─► tunnel + HUD
```

The code is in `mac/`; see [mac/README.md](../mac/README.md).

## Using it

1. Build and open the app (`mac/build.sh`).
2. Click **Start**, allow the mic and speech recognition. Put it on a projector with `F` (full screen).
3. Talk. Say "I'll sing it" to record a melody over the loop.
