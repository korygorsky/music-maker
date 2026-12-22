# Lumora for the Mac

Make a track with your voice: talk to change the music, sing to add a melody. A native app for macOS 27 or later,
with no web view. `NATIVE-PLAN.md` is the plan it follows; `PARITY.md` is how it compares with the web app.

```bash
brew install xcodegen
mac/build.sh                                        # builds build/Build/Products/Debug/Lumora.app
open mac/build/Build/Products/Debug/Lumora.app
```

Or `cd mac && xcodegen generate && open Lumora.xcodeproj` and run the **Lumora** scheme. If Xcode asks for a "Mac
Development" certificate, set `LUMORA_SIGNING_IDENTITY` to your certificate's hash, as `build.sh` does.

| Where | What |
|---|---|
| `Lumora/` | the app: its window, menu, keyboard and SwiftUI views |
| `Packages/LumoraStudio` | everything else about the app: the wiring and what the screen shows, with its tests |
| `Packages/Lumora{Core,Intent,Audio,Input,Visuals}` | the layers under it, each with a README |
| `LumoraWeb/` | the web app in a window: the spike this replaces, kept until parity (below) |

```bash
for p in Core Intent Audio Input Visuals Studio; do (cd mac/Packages/Lumora$p && swift test); done
```

Songs are kept in `~/Library/Application Support/Lumora` as JSON, saved as you go. Recorded instruments download the
first time they're used, into `Samples` there; until then (or offline) a synth plays the part.

## Claude

Sentences go to Claude through App Attest: no key in the app, no proxy. The client ID is `LUMORA_CLAUDE_CLIENT_ID` in
`project.yml`; it isn't a secret. When Claude can't be reached the offline rules read the sentence, and the first
time the stream says why. "Test the Claude connection" on the start screen tells you before you begin.

**It doesn't connect yet (2026-12-22).** Apple attests the app, then Claude's service refuses it (HTTP 401,
"Authentication failed", from `app-attest/register`). The likely cause is the team. The app is signed by
`GV92JV3774` (Kory Gorsky), so Apple vouches for `GV92JV3774.ca.gorsky.lumora`. This project's notes said to register
the Console integration for `2PWADVMHU3`, which is Zurp, Inc.; this Mac's certificates for that team expired in 2023
and 2024, so the app can't be signed by it. The integration needs team `GV92JV3774` and bundle ID `ca.gorsky.lumora`.
If that gives a new client ID, put it in `project.yml`.

The App Attest entitlement isn't in the app. Signing with it fails (`"Lumora" requires a provisioning profile`), and
Apple attests the app without it.

## Checking it quietly

| Flag | |
|---|---|
| `--silent` | runs the sound engine but sends the speakers silence |
| `--no-mic` | never opens the mic or asks for it |
| `--mic-file a.wav` | plays a recording as the mic: commands said, or a melody sung |
| `--data folder` | keeps songs there, not with the real ones |
| `--report r.json` | writes what the app is doing twice a second: the song, notes drawn, energy, frame rate, what's on screen |

```bash
open -n mac/build/Build/Products/Debug/Lumora.app --args --silent --no-mic --data /tmp/lumora --report /tmp/lumora.json
```

## The web hybrid (`LumoraWeb`)

A SwiftUI window around the web app, with speech recognition done on this Mac by Apple's SpeechAnalyzer. Nothing in
`src/` changes: it injects `LumoraWeb/SpeechPolyfill.js`, a `SpeechRecognition` that `src/input/speech.ts` uses as it
is. Build it with `mac/build.sh LumoraWeb`. Its bundle ID is now `ca.gorsky.lumora.web`, so macOS asks for the mic
again, and songs made in it under the old ID stay behind with that ID.

- **Debug** builds load the Vite dev server (`npm run dev`, port 5173), so web edits hot-reload.
- **Release** builds, or `--bundled`, serve the built web app (`npm run build`, copied into the bundle) from
  `http://127.0.0.1:47615`. The port is fixed because songs live in localStorage, which belongs to the origin.
  Note: the bundled copy has no `/api/intent`, so it uses the offline rules.

### Spike harnesses

Each runs, writes JSON, and quits (`LumoraWeb/Spikes.swift`):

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

### What the spikes found (2026-12-20)

- Shell: works, but launched while another app is in front, SwiftUI may not create the window; the page is then
  hidden, so WebKit never starts audio and speech.ts never listens. The harness opens a window itself. (Fixed in the
  native app, which makes its window with AppKit.)
- Speech: one native session drives speech.ts unchanged. In Kory's voice 8/8 commands came through word for word
  ("baseline" for "bassline"); finals about 0.6–1.5 s after speech ends.
- Echo cancellation: not needed (headphones). Apple's voice processing fails or hangs with a USB mic and the built-in
  speakers.
Launch through `open` (as the script does): started straight from a shell, macOS may not activate the app.
