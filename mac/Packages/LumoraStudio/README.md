# LumoraStudio

The Mac app without its window: what `src/main.ts` did in the web app (removed; `03a3162` is the last commit that has it). It connects the other five packages and
holds what the screen shows, so all of it is tested with `swift test`. The app target (`mac/Lumora`) draws it and
passes keys and clicks back.

```
 typed ──────────────┐
 mic ─> SpeechInput ─┴─> Studio.say ─> Producer (Claude, or the offline rules) ─> Session
                                                                                    │ every change
        ┌─────────────────────────────────┬─────────────────────────────────────────┤
        v                                 v                                         v
   SongDocument                 Playback: SongSound ─> AudioEngine          the panels (chips, tempo, stream)
 (saves as you go)                 score, position, energy ─> TunnelInput
```

| | |
|---|---|
| `Studio` | the whole app model. `Studio.Parts` is what it's built on: the real parts in the app, fakes in tests |
| `Playback` | the engine and the tunnel's input, which is handed the score the engine plays |
| `Mapping/` | Core's song as the engine's tracks and notes; the engine as the recorder's clock |
| `TakeFlow` | a sung line: count-in, take, notes, then the words that arrive late |
| `Panels/` | what each panel shows, one observable object each (`StreamLog`, `StatusLine`, `NoteHud`, `TrackChips`, `TapButton`, `LineUp`, `SongsPanel`). `LineUp` lines the picture up with the sound: while it's on, taps on the beat go to a `TapTest`, and what it finds becomes the engine's `pictureTrim` and is kept |
| `Input/` | the mic meter, the keyboard shortcuts, and stand-ins for the mic (`FileMicDriver`, `NoMicDriver`) |
| `ClaudeAccess` | App Attest with a client ID, or a stand-in that says there isn't one |
| `LaunchOptions` | the flags for checking the app quietly (see `mac/README.md`) |

Three things worth knowing:

- **Time.** The tunnel asks the engine, each frame, where the song is as heard at the moment the frame is seen, and
  draws the road there. The recorder goes the other way: a mic buffer's host time becomes a time on the engine's
  clock. `singerLatency` is the master chain's delay plus the output device's plus 10 ms. (The web app left out the master chain's.)
- **Words belong to a phrase's start.** A phrase goes where speech was going when it began: to that take's lyrics, or
  to the producer. It may be finished after the take is over, or while the next is sung.
- **One sentence at a time.** Each waits for the one before, and is read against the song that one left.

The tests render sound into memory, fake the mic, speech and Claude, and move time by hand.
