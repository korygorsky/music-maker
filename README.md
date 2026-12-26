# Lumora

Make a track with your voice. Talk to change the music while it loops; sing to add a melody.
A native Mac app (macOS 27 or later): a pink 3D tunnel for the projector, a live `JSON_STREAM` of what the AI
understood, and a note-transcription HUD while you sing. It rebuilds the "producing a music track using only our
voice" demo; [docs/PLAN.md](docs/PLAN.md) has what the video shows.

It began as a web app. That was removed on 2026-12-22, with its Node tooling; `03a3162` is the last commit that
has it.

## Run it

```bash
brew install xcodegen
```

```bash
mac/build.sh
```

```bash
open mac/build/Build/Products/Debug/Lumora.app
```

[mac/README.md](mac/README.md) covers signing, Claude, the packages and their tests, and running it silently.

Claude interprets what you say, through App Attest: there is no key to set up. When Claude can't be reached the
app uses built-in offline rules (good for the common requests, much less flexible) and says so. The start screen
has a **Test the Claude connection** link.

## Use it

- Click **Start**, allow the microphone and speech recognition, and talk. Wear headphones.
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
| `Shift+M` | mute the mic: no commands, no singing. The mic meter shows what the mic hears; its menu picks the microphone |
| `Enter` or `/` | type a request instead |
| `R` | sing a line |
| `P` | play / pause |
| `T` | tap the tempo: it follows the average of your last 10 taps |
| `S` | songs: name this song, open or delete a kept one (drafts included), start a new one |
| `H` | hide the overlays (visuals only) |
| `F` | full screen, for the projector |
| `Esc` | cancel a recording, close Songs, or leave full screen |

Every song is kept in `~/Library/Application Support/Lumora` as JSON, saved as you go: quitting picks up where you
left off, and opening another song or starting a new one never loses the old one. A song you haven't named is a
dated draft (the newest 20 drafts are kept); name it in **Songs** or by voice. You can also say:

- "save this as Sunset Disco", "call it Night Drive", "save it"
- "load disco jam", "open the lofi one", "go back to Night Drive"
- "new song", "start from scratch"

A name another song already has is refused rather than replacing that song.

Songs made in the web app are still in that browser's localStorage, but only a page at the same address can read
them: check out `03a3162`, run `npm install` and `npm run dev`, and copy the `music-maker.songs` value. Songs made
in the web-view hybrid are in that app's own WebKit data. The Mac app can't bring either over yet.

## How it works

Swift packages under `mac/Packages/`, each with a README and its own tests:

- `LumoraCore` the song model, chord theory, pattern generators, `applyOps` (which clamps and validates every
  edit the AI proposes), the offline rules and the saved songs.
- `LumoraIntent` sends the sentence and the song to Claude with a structured output schema and returns the edits.
- `LumoraAudio` the AVAudioEngine sound engine: sampled and synthesized instruments, effects, a formant "singer".
- `LumoraInput` the mic, speech recognition on this Mac, YIN pitch tracking, the melody recorder.
- `LumoraVisuals` the tunnel, in Metal.
- `LumoraStudio` the wiring between them and what the panels show; `mac/Lumora` is the window and its views.

## Sounds

Acoustic-style instruments play recorded samples, downloaded the first time a part uses them and then kept in
`~/Library/Application Support/Lumora/Samples`:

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
The first grand piano load is the biggest; after that it comes from the disk.

The samples come from public sample libraries at smpldsnds.github.io and from
gleitz's MIDI.js soundfonts; check their licenses before you distribute recordings or the app.

## Limits

- The vocal is a synth voice (formants on the vowels of your words), not a realistic human singer.
- One sung take per record request; it loops with the progression it was sung over.
- Headphones are assumed: there is no echo cancellation.
