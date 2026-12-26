# Lumora for the Mac

Make a track with your voice: talk to change the music, sing to add a melody. A native app for macOS 27 or later,
with no web view. It replaced a web app, which was removed from this repository on 2026-12-22 (`03a3162` is the
last commit that has it). `NATIVE-PLAN.md` is the plan the move followed; `PARITY.md` is how the two compared.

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

```bash
mac/test.sh            # every package's tests, then the app build: the check before any merge
```

It makes no sound, opens no mic and calls no service. `--no-build` skips the app build.

Songs are kept in `~/Library/Application Support/Lumora` as JSON, saved as you go. Recorded instruments download the
first time they're used, into `Samples` there; until then (or offline) a synth plays the part.

## Claude

Sentences go to Claude through App Attest: no key in the app, no proxy. The client ID is `LUMORA_CLAUDE_CLIENT_ID` in
`project.yml`; it isn't a secret. When Claude can't be reached the offline rules read the sentence, and the first
time the stream says why. "Test the Claude connection" on the start screen tells you before you begin.

**It works (checked 2026-12-22).** Claude Opus 5.5 answered the connection check in 3.1 s and five typed sentences in
2.6 to 5.4 s. The Console integration has to name the team that signs the app, `GV92JV3774`, and the bundle ID
`ca.gorsky.lumora`: with another team, Apple attests the app and Claude's service then answers 401.

**It attests once** (checked 2026-12-22: the first launch did, the next two didn't). Its key and token are kept in the
keychain, which needs the `keychain-access-groups` entitlement, and that needs the profile below: without one macOS
won't start the app. App Attest's own entitlement isn't in the profile, and Apple attests the app without it.

## Signing

The app is signed with a provisioning profile named **Lumora Mac Development**, for `ca.gorsky.lumora` and team
`GV92JV3774`. It isn't in the repo. It names one Mac and one certificate, and lasts until 2027-12-22. To build on
another Mac, add that Mac and its certificate to the profile in Apple's developer portal (Certificates, Identifiers &
Profiles), then download it and put it in `~/Library/Developer/Xcode/UserData/Provisioning Profiles`. The packages'
tests don't need it.

## Checking it quietly

| Flag | |
|---|---|
| `--silent` | runs the sound engine but sends the speakers silence |
| `--no-mic` | never opens the mic or asks for it |
| `--mic-file a.wav` | plays a recording as the mic: commands said, or a melody sung |
| `--data folder` | keeps songs there, not with the real ones |
| `--report r.json` | writes what the app is doing twice a second: the song, notes drawn, energy, frame rate, what's on screen |

A mistyped flag, or one without its path, stops the launch rather than open the real mic or the real songs.

```bash
open -n mac/build/Build/Products/Debug/Lumora.app --args --silent --no-mic --data /tmp/lumora --report /tmp/lumora.json
```

## Measuring a mix

`lumora-measure` renders a song without playing it and reports its loudness (LUFS), its true peak and where its
energy sits. Give it a song file, or the sentences that make a song (read by the offline rules):

```bash
cd mac/Packages/LumoraStudio
swift run -c release lumora-measure --say "make it disco" --say "bring in a bass line" --parts --wav /tmp/disco.wav
swift run -c release lumora-measure ~/Library/Application\ Support/Lumora/music-maker.songs.json --song "Night Drive" --json
```

`--parts` adds each part on its own, `--wav` keeps the audio, `--synth-only` uses no recorded instruments (and so
never downloads one). It only reads the song file.

## The test set

Sixty sentences someone might say, each with the song it's said to and what should come of it: the video's
script, music words, feelings ("make it sadder"), complaints ("it's muddy"), sections, misheard speech and
chatter. A vague request is never checked for an exact value, only for direction, scope and restraint.

```bash
cd mac/Packages/LumoraIntent
swift run lumora-eval                                  # the offline rules: free, part of the normal tests
LUMORA_LIVE_BEARER=$(ant auth print-credentials --access-token) swift run lumora-eval --models opus5_5 --rounds 3
```

`--warm` runs it the way the app does: every request begins with the same short opening, sent once first, so
the 9,000 tokens of instructions are read from the API's cache (about half the cost a sentence; see `PromptCache`).

`--format compact` runs the answer format that says only what changes (a third faster, half the output, but
not yet as reliable as the one the app uses: see `AnswerFormat`).

A Claude run counts what it spends, stops at its cap, and fails if a group falls more than one case below the
kept baseline. How to write a case, and every check, is in
`Packages/LumoraIntent/Sources/LumoraEvals/Resources/README.md`. To try a sentence of your own, add a line to
`kory.txt` beside it and run with `--kory`.

## What the web-view spike found (2026-12-20)

Before the native app there was a spike, `LumoraWeb`: the web app in a SwiftUI window, with speech recognition done
on this Mac. It was removed with the web app. What it found still shapes the native app:

- Shell: launched while another app is in front, SwiftUI may not create the window. The native app makes its
  window with AppKit.
- Speech: in Kory's voice 8/8 commands came through word for word ("baseline" for "bassline"); finals about
  0.6–1.5 s after speech ends.
- Echo cancellation: not needed (headphones). Apple's voice processing fails or hangs with a USB mic and the built-in
  speakers.

Launch through `open`: started straight from a shell, macOS may not activate the app.

## The automatic mix

Nobody sets levels in Lumora. The engine brings every instrument to one loudness, the app places each part by
its role (drums and bass up front, chords under the tune, pads and arps back, a little spread left and right)
and brings the whole song to about -14 LUFS, the loudness streaming services play at.

The app can't listen ahead, so that last step is an estimate from what's in the song: which parts play, how far
each was turned, how loud its instrument is in the pattern it plays and how fast the song goes. It comes in
with the notes, on the bar line. Expect it within about 2 dB.

```bash
mac/mix-check.sh
```

renders eighteen reference songs silently, each once and as the app plays it, and fails unless every one reads
within 1 of -14 LUFS with its peak under -1 dB. Twelve are the songs the estimate's two master constants were
fitted to; six are not. Give it a folder to keep the audio (`mac/mix-check.sh ~/Desktop/mix`).

The levels are measured, not chosen: after changing a synth patch, a sample set, a pattern or the master, run
`swift run -c release lumora-measure --calibrate` in `Packages/LumoraStudio` (under a minute) and paste what it
prints over `InstrumentLevel+Measured.swift`. It needs every recorded instrument on this Mac and never
downloads. What is chosen is in `Mix.swift`: each role's level and place, and the two master constants.
