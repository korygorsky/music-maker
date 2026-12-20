# Music Maker: plan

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

Their stack was Google Antigravity + "Gemini Helium". This rebuild uses:

- **Speech in:** Web Speech API (Chrome), hands-free or push-to-talk, plus a text box.
- **Understanding:** Claude (`claude-opus-5-5`, low effort, structured output) turns each sentence
  into song edits. With no credentials it falls back to an offline rule parser so the app still works.
- **Sound:** Tone.js, every instrument synthesized (no sample downloads).
- **Singing → notes:** YIN pitch tracking on the mic, quantized to the song's 1/16 grid.
- **Vocal:** a formant "singer" that sings the recorded melody on vowels taken from the words you sang
  (captured by speech recognition while you sing). It is a synth voice, not a realistic human voice.
- **Visuals:** Three.js tunnel with bloom, reactive to the kick and to every note played.

## Architecture

```
mic ─► SpeechRecognition ─► transcript ─► /api/intent (Claude) ─► ops ─► applyOps(song) ─► engine
                                   └──────► local rule parser (offline) ┘                   │
mic ─► YIN pitch ─► note segmenter ─► quantizer ─► melody take ─► lead / vocal track ───────┤
                                                                                           ▼
                                            Tone.Transport 16th-step scheduler ─► instruments ─► speakers
                                                                   └──► visual events ─► tunnel + HUD
```

- `src/song/` pure, tested: schema (zod, shared with the server), chord theory, pattern generators, `applyOps`.
- `src/audio/` Tone.js engine, instrument factory, formant singer.
- `src/input/` speech recognition, pitch tracking, melody recorder.
- `src/intent/` API client + offline parser.
- `src/visuals/`, `src/ui/` tunnel, JSON stream, note HUD, track chips, status pill.
- `server/` Vite middleware: `POST /api/intent` calls Claude with the song state + transcript.

## Using it

1. `npm install`, then `ant auth login` (or set `ANTHROPIC_API_KEY`), then `npm run dev`.
2. Open it in Chrome, click **Start**, allow the mic. Put it on a projector with `F` (fullscreen).
3. Talk. Say "I'll sing it" to record a melody over the loop.
