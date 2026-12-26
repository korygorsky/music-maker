# Lumora for Mac: the move to native Swift

**The web app was removed on 2026-12-22.** Kory decided to be Mac only and the web app, its Node tooling and the web-view hybrid were
removed without waiting for the listening checks in `PARITY.md`. `03a3162` is the last commit that has them. The
rest of this file is the plan as it was written, and names files that are no longer here.

Kory's decisions (2026-12-20):
- **The Mac app replaces the web app.** The web version keeps working until the Mac app matches it, then freezes.
- **Rebuild in layers.** The core first, with its tests; then audio, input, UI and visuals; switch over at parity.
  Today's hybrid keeps running the whole time.
- **The sound has to be as good, not identical.** Same instruments and effects, rebuilt natively and tuned by ear.
- **Headphones** are assumed, so there's no echo cancellation.
- **macOS 27+.** Claude through App Attest (the Claude for Foundation Models package): no key in the app, no proxy.

What's moving: about 5,500 lines of TypeScript plus 1,500 lines of tests (`src/`), and the Claude route (`server/intent.ts`).

## Shape

Swift packages under `mac/Packages/`, each with its own tests. The app target only wires them together.

| Package | Replaces | Depends on |
|---|---|---|
| `LumoraCore` | `song/` (schema, model, theory, patterns, ops), `intent/localParser.ts`, `app/` (library, session, document), `input/tapTempo.ts`, `ui/describe.ts` | nothing (Foundation only) |
| `LumoraIntent` | `server/intent.ts` + `intent/client.ts`: Claude with App Attest, structured output | Core |
| `LumoraAudio` | `audio/` (Tone.js engine, synths, smplr samples, formant vocal, effects) | Core's event types |
| `LumoraInput` | `input/microphone.ts`, `pitch.ts` (YIN, on vDSP), `recorder.ts`, `speech.ts` (the native bridge already works) | Core |
| `LumoraVisuals` | `visuals/tunnel.ts` (Three.js + bloom) as Metal | a played-note feed |
| `LumoraStudio` | `main.ts` and what `ui/*` shows: the wiring and the panels' contents, without a window | all of the above |
| app (`mac/Lumora`) | `ui/*`, `style.css`, `index.html`: the window and SwiftUI views | Studio |

## Layers, in order

### 1. Core (first; everything else builds on it)
- Codable types with the same JSON shape as the web app's, so saved songs and Claude's output both decode unchanged.
  Validation replaces zod.
- Port theory, patterns (`eventsAt`, `chordAt`), ops (`applyOps`), the offline rules, and the library/session/document logic.
- **Parity by golden files:** a script runs the TypeScript (song ops, offline-rule transcripts, pattern events per
  step) and writes the results to JSON. The Swift tests must produce the same JSON. Port the 1,480 lines of
  existing tests alongside.
- Storage: JSON in Application Support. Import the songs saved in the web app's localStorage (one-time export
  from the web app).

### 2. Intent (after Core)
- The same system prompt and op schema as `server/intent.ts`, sent through the Foundation Models package with
  App Attest. Claude first, offline rules only when the call fails (as today in `client.ts`). The Intent
  spike confirmed it: the rules claimed 9 of 10 test sentences but agreed with Claude on only 3.
- Measure command → music-change time here; this is the delay people feel most.

### 3. Audio (can start alongside Core, against its own small event types)
- AVAudioEngine. A scheduler on the audio clock: look ahead about 100 ms and schedule sample-accurately, so
  timing doesn't depend on the main thread (in the web view, timers dropped to 7/s when minimized).
- Sampled instruments: the smplr packs (smpldsnds soundfonts and drum machines) downloaded once and cached on
  disk, played by a native sampler.
- Synths (Tone PolySynth/FM/Membrane/Metal/Noise voices in `instruments.ts`) and the formant vocal as
  `AVAudioSourceNode` DSP.
- Effects per track: reverb, delay, chorus, Leslie, phaser, tremolo, auto-pan, filter. Use AU built-ins where
  they sound right, custom DSP otherwise.
- Ducking while someone sings, as today.

### 4. Input (after Core; small)
- Mic through AVAudioEngine; YIN pitch on vDSP; the note segmenter and quantizer; the melody recorder.
- Speech: the spike's `SpeechBridge` minus the web polyfill. Hands-free and push-to-talk modes, mute, lyrics routing.

### 5. Visuals (can start alongside Core)
- The pink tunnel in Metal (MTKView): rings that pulse on the kick, a block per played note colored by role,
  energy-driven color, bloom. Fed by the audio engine's played notes.

### 6. UI and switch-over (last)
- SwiftUI: stream panel, note HUD, track chips, status line, mic meter, songs panel, tap button, keyboard shortcuts.
- Fix the spike's launch bug: the window must always open, even when launched behind another app.
- Parity checklist against the web app (`PARITY.md`), then remove the WKWebView, tag the last web version and freeze it.

## Running in parallel

Core, Audio and Visuals don't touch each other's files, so three sessions can work at once, each in its own
package folder on its own branch off `kory/mac-shell-spike`. `project.yml` is wired up once at the end of each
layer, not by every session. Intent, Input and UI follow once Core lands.

## Open questions for later
- Distribution: Developer ID (direct download) or the Mac App Store.
- Whether to keep the web app's URL alive as a "download the Mac app" page once it's frozen.
