# Lumora for the Mac (spike)

A SwiftUI window around the web app, with speech recognition done on this Mac by Apple's SpeechAnalyzer.
macOS 27 or later. Nothing in `src/` changes: the app injects `Lumora/SpeechPolyfill.js`, a
`SpeechRecognition` that `src/input/speech.ts` uses as it is.

```bash
brew install xcodegen
cd mac && xcodegen generate && open Lumora.xcodeproj
```

- **Debug** builds load the Vite dev server (`npm run dev`, port 5173), so web edits hot-reload.
- **Release** builds, or `--bundled`, serve the built web app (`npm run build`, copied into the bundle) from
  `http://127.0.0.1:47615`. The port is fixed because songs live in localStorage, which belongs to the origin.
  Note: the bundled copy has no `/api/intent`, so it uses the offline rules until Claude moves into Swift.

## Spike harnesses

Each runs, writes JSON, and quits (`Lumora/Spikes.swift`):

| | |
|---|---|
| `--transcribe out.json a.wav …` | recognize spoken files; silent, no mic |
| `--probe out.json` | what the page can use in the web view (secure context, audio, Cache Storage, playing while minimized) |
| `--voice-check out.json` | silent: shows 8 commands; the person reads each aloud |
| `--listen-check out.json` | quick: Start, then one spoken phrase; does the page's listening reach the native side |
| `--mic-check out.json` | the native and page mics alone, in a quiet room |
| `--echo-test out.json` | how loudly the music bleeds into the mic, with and without echo cancellation |
| `--speech-test out.json` | speak commands through the speakers while the music plays |

All but `--transcribe` need someone at the Mac (screen unlocked, mic permission). The last two play music out loud
(`./run-live-spikes.sh`); they're moot with headphones, which is the plan.

## What the spikes found (2026-12-20)

- Shell: works. Bug to fix: launched while another app is in front, SwiftUI may not create the window; the page is
  then hidden, so WebKit never starts audio and speech.ts never listens. The harness opens a window itself.
- Speech: one native session drives speech.ts unchanged. In Kory's voice 8/8 commands came through word for word
  ("baseline" for "bassline"); finals about 0.6–1.5 s after speech ends.
- Echo cancellation: not needed (headphones). Apple's voice processing fails or hangs with a USB mic and the built-in
  speakers.
Launch through `open` (as the script does): started straight from a shell, macOS may not activate the app.
