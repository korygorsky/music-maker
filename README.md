# Music Maker

Make a track with your voice. Talk to change the music while it loops; sing to add a melody.
A rebuild of the "producing a music track using only our voice" demo: a pink 3D tunnel on the
projector, a live `JSON_STREAM` of what the AI understood, and a note-transcription HUD while you sing.
See [docs/PLAN.md](docs/PLAN.md) for what the video shows and how this maps to it.

## Run it

```bash
npm install
npm run dev        # http://localhost:5173 — open it in Chrome
```

Claude interprets what you say. Sign in once so the dev server can call it:

```bash
brew install anthropics/tap/ant
ant auth login     # or: export ANTHROPIC_API_KEY=...
```

Without credentials it still works, using built-in offline rules (good for the common requests,
much less flexible). The start screen has a **Test the Claude connection** link.
`MUSIC_MAKER_MODEL` overrides the model (default `claude-opus-5-5`, low effort for speed).

## Use it

- Click **Start**, allow the microphone, and talk. It listens hands-free by default.
- Things that work: *"We want some disco chords. D minor 7, two bars, into F major 7, into G."* ·
  *"Make it an organ with a Leslie and a phaser."* · *"Bring in a bass line."* · *"Make the bassline more live."* ·
  *"Classic house piano."* · *"Sparkly arpeggiator on top."* · *"Bring in a tambourine."* · *"Go live drums."* ·
  *"128 BPM."* · *"Kill the drums."* · *"More reverb on the keys."*
- **Singing:** say *"I'll sing you a lead line"*. It counts in to the next bar and records one loop
  while the music plays. Your notes appear in the HUD and become the lead. The words you sing are captured too:
  then say *"make it a female vocal"* (or male, or choir).

| Key | |
|---|---|
| `M` | switch hands-free / push-to-talk (hold `Space` to talk) |
| `Shift+M` | mute the mic (or click 🎙): no commands, no singing. The mic meter beside it shows what the mic hears; its menu picks the microphone |
| `Enter` or `/` | type a request instead |
| `R` | sing a line |
| `P` | play / pause (or click ⏸) |
| `T` | tap the tempo (or click **TAP**): tap on the beat; it follows the average of your last 10 taps |
| `S` | songs (or click **SONGS**): name this song, open or delete a kept one (drafts included), start a new one |
| `H` | hide the overlays (visuals only) |
| `F` | fullscreen, for the projector |
| `Esc` | cancel a recording |

Every song is kept in this browser (localStorage), saved as you go: a reload or a closed tab picks up where you
left off, and opening another song or starting a new one never loses the old one. A song you haven't named is a
dated draft (the newest 20 drafts are kept); name it in **Songs** or by voice. You can also say:

- "save this as Sunset Disco", "call it Night Drive", "save it"
- "load disco jam", "open the lofi one", "go back to Night Drive"
- "new song", "start from scratch"

A name another song already has is refused rather than replacing that song. Songs don't travel between
browsers or computers.

Tips: use Chrome (speech recognition). The music coming out of the speakers can confuse the
recognizer and the pitch tracker; headphones or a directional mic close to whoever is talking help a lot.

## How it works

- `src/song/` the song model (zod schema shared with the server), chord theory, pattern generators,
  and `applyOps`, which clamps and validates every edit the AI proposes. Pure and unit-tested.
- `src/audio/` Tone.js engine: a 16th-note clock asks each track what to play; per-track effects (Leslie,
  phaser, chorus, drive, filter) and shared reverb/delay; a formant "singer" for vocals.
- `src/audio/samples.ts` recorded instruments (see Sounds below); `src/audio/instruments.ts` the synth patches.
- `src/input/` Web Speech API, YIN pitch tracking → note segmentation → quantizing to the grid.
- `src/intent/` calls `/api/intent`, falls back to `localParser.ts` offline.
- `server/` a Vite middleware that sends the transcript and song state to Claude with a structured
  output schema and returns the edits.
- `src/visuals/` the Three.js tunnel; `src/ui/` the overlays.

```bash
npm test           # theory, patterns, ops, pitch tracking, and the video's session replayed offline
npm run typecheck
npm start          # production build + preview server
```

## Sounds

Acoustic-style instruments play recorded samples, loaded through [smplr](https://github.com/danigb/smplr)
the first time a part uses them and then kept in the browser's cache:

| Instrument | Samples |
| --- | --- |
| house piano | Splendid Grand Piano |
| electric piano | Wurlitzer EP200 |
| organ, strings, brass, live/slap bass, flute, whistle, bell | General MIDI soundfont (MusyngKite) |
| drums: 909, 808, live, disco | Roland TR-909, TR-808, LinnDrum LM-2, Linn LM-1 |
| tambourine, shaker, cowbell, conga, clap, open hat, rimshot | LinnDrum LM-2 (rimshot: TR-909) |

Synth sounds (pads, synth/sub/acid bass, saw and square leads, the sparkle arp) stay synthesized, and the
vocals (female, male and choir) stay formant voices, because samples can't sing your words. Every sampled instrument plays its
synth patch until its samples arrive, and keeps it if they can't load (offline), so nothing goes silent.
The first grand piano load is the biggest (about 170 files); after that it comes from the cache.

The samples come from public sample libraries hosted by smplr's author (smpldsnds.github.io) and from
gleitz's MIDI.js soundfonts; check their licenses before you distribute recordings or the app.

## Limits

- The vocal is a synth voice (formants on the vowels of your words), not a realistic human singer.
- Speech recognition sends audio to the browser vendor's service (Chrome: Google).
- One sung take per record request; it loops with the progression it was sung over.
