# LumoraInput

Layer 4 of the native Mac app (see `mac/NATIVE-PLAN.md`): the microphone, the sung-pitch tracker, the melody
recorder and speech recognition. It replaces the web app's `src/input/microphone.ts`, `pitch.ts`, `recorder.ts`
and `speech.ts` (`tapTempo.ts` is already in LumoraCore). Swift 6, macOS 27, depends on LumoraCore only.

```bash
cd mac/Packages/LumoraInput
swift test                                   # everything, including the pitch goldens and real speech recognition
swift run lumora-input-check                 # sing for 6 s, see the notes it heard (silent: plays nothing)
swift run lumora-input-check --list          # the inputs it can open
swift run lumora-input-check --save x.wav    # also keep what the mic heard, to look into a take that came out wrong
swift run lumora-input-check --file x.wav    # the same report for a recording
```

No test needs a live mic or plays sound. The pitch tests read WAV files and raw frames; the speech tests feed
spoken commands from audio files to the real on-device recognizer, about 17 s in all.

## What's in it

| File | Ported from | What it gives you |
| --- | --- | --- |
| `Pitch.swift` | `pitch.ts` | `detectPitch` (YIN, on vDSP), `voicedPitch`, `rms`, `levelMeter`, `NoteSegmenter`, `quantize` → Core's `MelodyNote`s, `beatLabel`, `minVoiceLevel` |
| `PitchTracker.swift` | the recorder's analyser polling | `PitchTracker`: samples in any chunk size → a `PitchFrame` every 12 ms over the latest 2048 samples. |
| `AudioSamples.swift` | (none) | `AudioFileSamples` reads a file as mono Float32, the way the mic delivers it, and writes one. |
| `Microphone.swift` | `microphone.ts` | `@MainActor Microphone`: `open()`, `use(id)` (switch input, remembered under the web app's key `music-maker.mic`), `setMuted`, `close()`, `subscribe` (status), `subscribeLevel` (0–1 meter), `listen` (the samples, on the audio thread). `MicStatus` is closed, open (device, inputs, sample rate) or blocked (`MicError`: denied, no input, gone, failed). |
| `SystemMicDriver.swift` | `getUserMedia`, `enumerateDevices` | The real driver: Core Audio lists the inputs (id = device UID, which survives restarts), AVAudioEngine opens one. Raw input, never voice processing. Restarts itself when the hardware's format changes; reports the input gone when it's unplugged. |
| `MelodyRecorder.swift` | `recorder.ts` | `@MainActor MelodyRecorder(clock:microphone:)`: `record(bars:progress:)` → Core's `RecordedMelody`; `cancel()` or cancelling the calling task ends a take. `Take` is the pure part (frames in, progress and notes out). `BarClock` is what it needs from the music's clock. `FrameSource` turns mic buffers into frames on the audio thread. |
| `Speech/SpeechInput.swift` | `speech.ts` | `@MainActor SpeechInput(recognizer:callbacks:)`: the web app's state machine (hands-free and push-to-talk, holding, mute, lyrics routing, restarts, the interim flush), driving a `Recognizer` in place of the browser's SpeechRecognition. A session reports one `RecognitionEvent` enum (started, result, error, ended). |
| `Speech/AnalyzerRecognizer.swift` | the web-view spike's `SpeechBridge.swift` | `AnalyzerRecognizer`: SpeechAnalyzer + SpeechTranscriber, on-device, with the music vocabulary as contextual strings. Audio sources: `MicrophoneSpeechAudio` (the app's mic) and `FileSpeechAudio` (tests). |
| `Speech/MusicVocabulary.swift` | the spike's `MusicVocabulary` | The phrases the recognizer is told to expect, and `commandText`, which puts right what it still mishears: "baseline", "base line" and "vaseline" become "bassline"; "the base" and "base guitar" become bass. Commands only; lyrics are left as sung. |

## Wiring it into the app

```swift
let mic = Microphone(store: JSONFileStore.applicationSupport())   // the same store as the songs
let recorder = MelodyRecorder(clock: engine, microphone: mic)     // engine: LumoraAudio's AudioEngine
let speech = SpeechInput(recognizer: AnalyzerRecognizer { MicrophoneSpeechAudio(microphone: mic) },
                         callbacks: SpeechCallbacks(onInterim: …, onFinal: { text, route in … }, onState: …))
```

`AudioEngine` already has `now`, `bpm`, `barSeconds()`, `nextBar(minLead:)` and `duck(_:at:)`. The app target
adds the other two `BarClock` requirements, which have no defaults on purpose:

- `singerLatency`: how late the singer hears the music, plus the mic's delay. The web app used the output latency
  the browser reported plus 10 ms; here, the engine's output latency plus its `masterLatency`, plus 10 ms.
- `clockTime(hostSeconds:)`: a mic buffer's host time on the engine's clock. `now - (hostSeconds() - h)` holds
  for an audio clock within a take.

Mute is wired once: `Microphone.setMuted` silences the samples for everything that listens (the recorder and
`MicrophoneSpeechAudio`), and `SpeechInput.setMuted` stops the recognizer. The app calls both, as the web app does.

## Parity with the web app

Before the web app was removed (`03a3162` is the last commit that has it), a script ran its `pitch.ts` over
synthetic cases and wrote what it got into `Tests/LumoraInputTests/`:

- `Golden/frames.f32`: 43 frames of raw Float32 samples: pure sines from 82 to 1046 Hz, voice-like tones at
  48 and 44.1 kHz, noise, breath, silence, a tone too quiet to count, glides, notes out of range, short buffers,
  a DC offset, and 15 sung frames with vibrato over chords bleeding from the speakers. Each also runs
  `detectPitch` with narrowed `minHz`/`maxHz`.
- `Audio/sung-phrase.wav` (48 kHz) and `Audio/sung-over-music.wav` (44.1 kHz, with a chord loop bleeding in):
  sung phrases with vibrato, a glide, breath and gaps, run through the whole pipeline frame by frame (tracker,
  segmenter, quantizer at several tempos and offsets).
- `Golden/pitch.json`: every expected value, plus 47 segmenter cases (fed frame by frame, checking each push's
  result and `current()`), 70 quantizer cases (60 random, and the edges: halves, a note half a step early,
  overlaps, speaker bleed, the last step), the meter and the beat labels.

The signals are saved, not regenerated, so Swift reads exactly the samples the TypeScript saw. Tolerances
(`PitchGoldenTests.swift`):

- **Pitch, RMS, meter, segmenter notes: 1e-12 relative**; every case is measured within 1e-14. The YIN sums
  run in double precision on vDSP and store Float32 per lag, as the web's `Float32Array` does; only the order of
  the additions differs.
- **Whether a frame has a pitch, how many notes, the quantized steps, lengths and MIDI notes: exactly.**
  The quantizer rounds like JavaScript's `Math.round` (halves up, so a note half a step early lands on step 0).

### Re-recording the goldens

The TypeScript that first wrote the expected values is gone, and the Swift tests can now rewrite them. After
changing the pitch tracking on purpose:

```bash
cd mac/Packages/LumoraInput
swift test                    # the golden cases the change breaks fail
LUMORA_RECORD=1 swift test    # writes what Swift computes now over the values that don't match
git diff --stat               # read what moved before committing it
swift test                    # passes against the new goldens
```

- **Only `Golden/pitch.json` is rewritten.** The signals (`Golden/frames.f32`, `Audio/*.wav`) and the inputs
  in `pitch.json` (each segmenter case's frames, each quantizer case's notes, each take's start and tempo) stay
  as they are.
- **Only what doesn't match is rewritten.** A value that passes its check is left alone and the rest of the
  file is kept byte for byte, so a record run with no change in behaviour changes nothing. A check covers one
  note, one frame or one quantized take, and what fails is rewritten whole: when one number in a note moves,
  the note's other numbers are written as Swift has them too, last bit included. A list (a phrase's frames, a
  segmenter's notes) is rewritten item by item, or whole when its length changed.
- It prints what it did (`[record] pitch.json: 58 values recorded`). Recording makes the tests pass whatever
  the code does, so read the diff.
- To add a case, add a line to `pitch.json` by hand with its inputs and an empty value of the right kind for
  each expected one (`0`, `null`, `[]`), then record.

The recorder is LumoraCore's `GoldenRecorder` target, which is test support only (see LumoraCore's README).

The spoken commands in `Tests/LumoraInputTests/Audio/speech-*.m4a` are the Mac's own text to speech, made by
`Scripts/make-speech-fixtures.sh` (it writes files and plays nothing).

The tests also port `src/input/pitch.test.ts`, `microphone.test.ts` and `speech.test.ts` case for case. The
microphone cases run against a fake driver in place of `getUserMedia`. `recorder.ts` had no tests; its tests here
run a take from the sung phrase through a fake mic and clock and get the golden notes back.

The web app's segmenter is `NoteSegmenter(maxLostFrames: 0)` and its pitch detector is `detectPitch(…, octaveSlack:
.infinity)`; the goldens run them that way (see the first two differences below).

## Where it differs from the web app, on purpose

- **A held note rides over short gaps.** The web app ended a note at the first 12 ms frame with no pitch. On a real
  voice the tracker loses a frame or a few mid-note: the first live take of held notes (2026-12-26) came back as ten
  pieces of two notes, with gaps of 10 to 50 ms. Once a note
  has settled, `NoteSegmenter` now carries on if the same pitch (within `jump`) comes back after up to five lost
  frames (60 ms). The cost: the same note sung again after a silence of up to 70-80 ms counts as one (a frame looks
  at 43 ms of sound, so it bridges a little of the silence itself). A stray pitch at the edge of a gap can still
  split a note, and a half-step sung right after one can be swallowed if the first note was sharp.
- **No octave slips on a strong overtone.** The web app took the first YIN dip under 0.4. In the first live melody
  (2026-12-26), notes around G3 often had a shallow dip (0.2-0.4) at G4 before the real one (about 0), so they
  jumped up an octave: 63 frames, now none. `detectPitch` moves to the dip at twice the period when that's more
  than `octaveSlack` (0.15) deeper. The cost: music in the mic exactly an octave below the voice, and louder than
  about -12 dB under it, can read as the note. Headphones avoid that.
- **Frames on a fixed hop, not a timer.** The web recorder read the analyser's latest 2048 samples whenever its
  12 ms timer fired. `PitchTracker` frames every 12 ms of samples instead, so the same audio always gives the
  same frames, from the mic or a file. The 12 ms tick still drives the count-in and progress.
- **Speech hears the picked input.** The browser's recognizer always used the system default input;
  `MicrophoneSpeechAudio` feeds it from the `Microphone`, so picking an input applies to commands too.
- **No echo cancellation.** The web asked for it; headphones are assumed now, and Apple's voice processing fails
  with a USB mic plus the built-in speakers.
- **Typed statuses.** `MicStatus.blocked` carries a `MicError` (denied, no input, …) rather than a browser
  message. The status carries the sample rate instead of an `AnalyserNode`.
- **"bassline" fixes.** Commands go through `MusicVocabulary.commandText` (see above); the web app has no such
  step.
- **No retry storm.** A session that ends without starting (no mic to open, say) waits twice as long before each
  new try, up to 5 s; the web app retried every 150 ms.
- **A recognizer that can't run says so.** No on-device model reports `unsupported`, where the web app only knew
  "unsupported" when the browser had no SpeechRecognition at all.

## Not done or not checked yet

- **Live mic, partly tried.** `lumora-input-check` has heard the MacBook's own mic at 48 kHz (2026-12-26). Device
  switching, unplugging and format changes in `SystemMicDriver` haven't been tried.
- **Fast singing, not checked note by note.** The first live take came out badly (a pitch in a third of the frames)
  and wasn't kept; a second one tracked well once the octave slips were fixed.
- `BarClock` isn't wired to `AudioEngine` yet; that belongs in the app target (layer 6).
- A take that spans an input switch starts its frame count again from the new input's first buffer; notes sung
  across the switch may split or join.
