# LumoraAudio

The native audio layer for the Mac app (layer 3 of `mac/NATIVE-PLAN.md`). It replaced the web
app's `src/audio/`: `engine.ts`, `instruments.ts`, `samples.ts`, `vocal.ts`, `vowels.ts` and
`context.ts` (removed; `03a3162` is the last commit that has them). Swift 6, macOS 27, no dependencies outside Apple's frameworks.

```bash
swift build
swift test                          # synth, effects, engine timing, sample cache (offline, no network)
LUMORA_SAMPLE_TESTS=1 swift test    # also downloads every sampled instrument and checks it sounds
swift run lumora-audio-demo disco.wav            # renders the 4-bar disco loop to a WAV, silently
swift run lumora-audio-demo disco.wav --synth-only
swift run lumora-audio-demo --play               # plays it out loud through the default output
```

The demo is Dm7–Fmaj7–G–G at 118 bpm with chords, bass, drums and an arp. It lives in its own
target, `LumoraAudioDemoSong`, so it doesn't ship in the library.
A release build renders its 18.8 s in 0.2 s with samples and 0.44 s synth-only.

## How it fits together

```
StepSource ──> Scheduler (100 ms look-ahead, audio clock) ──> EventQueue (lock-free) ──┐
                                                                                        v
  track: AVAudioSourceNode [instrument → inserts → volume × duck] ─┬─> dry ─────────> bus 0.8
                                                                   ├─> reverb send ─> Reverb2 ──┤
                                                                   └─> delay send ──> Delay ────┤
                                                                                 └ 0.25 → reverb send
  bus ─> compressor (AUDynamicsProcessor) ─> limiter (AUPeakLimiter) ─> main mixer at -1 dB
```

- **`AudioEngine`** (main actor) is the public API: `start`, `shutdown`, `play`, `stop`, `bpm`,
  `setTracks` (adds, updates and removes tracks to match the song), `setStepSource`, `nextBar(minLead:)`, `barSeconds()`, `duck(_:at:)`,
  `onNote(_:)` (the played-note feed), `onSchedule(_:)` (the same notes about 100 ms early, with the host
  time each will be heard), `heardPosition(atHost:)` (where the song is as heard, from any thread: the clock moved back by the master chain's delay, the delay the device reports, and `pictureTrim`, a correction for devices later than they say), `arrival`
  and `onArrival` (which show's notes play from which step: together, what a picture of the song needs to draw
  the notes that are heard), `energy`, `clockTime(atHost:)` and, offline,
  `render(seconds:)`. `silent: true` runs all of it but sends the device silence.
- **The scheduler** runs every 10 ms on a high-priority queue in realtime, and before each 512-frame
  chunk offline. It works ahead by 100 ms on the audio clock and keeps step times as a running sum in
  samples, so odd tempos don't drift. A tempo change applies from the next step not yet scheduled.
  It calls the step source with its lock released, so reading the transport never waits on the song.
  Play starts 50 ms ahead, on step 0, so loops start on the bar.
- **Tracks** render in their own `AVAudioSourceNode`. Each buffer is split at the frame offset of
  every event, so notes start on the exact sample asked for: the timing test checks 17 beats are
  exactly 24,000 samples apart at 120 bpm. Nothing on the render thread allocates, frees or waits
  on a lock (it only try-locks). Instrument swaps hand over through generation counters and let the
  old instrument ring out; the main side frees it. Drum hits are resolved to sample regions when a
  bank loads, so a hit is an array index.
- **The played-note feed** reports role, notes, velocity, duration and audio-clock time, on the main
  actor, at the time each note is heard: its audio-clock time plus the master chain's and the
  device's latency (offline: as the render passes it). Muted tracks report nothing.
- **`energy`** (0 to 1) is what the web app's analyser fed the tunnel: the same 128-sample FFT, Blackman
  window, smoothing and scale (`EnergyMeter`). The render thread copies the bus into a ring and whoever asks
  works out the readings since, one per 1/60 s of sound. A tap won't do: it delivers 100 ms at a time even
  when asked for 10 (measured 2026-12-22). The web's analyser sits before the ducking and this bus after it,
  so the meter divides the ducking back out.
- **Host time.** Each render notes which host time its first sample had, so a time on the audio clock turns
  into a host time and back without drifting: that's how sung notes and drawn notes line up with the music.
- **Ducking** (`duck(true, at:)`) dips every track by 10 dB over 0.15 s from the time given, for
  when someone sings.

Roles, instruments, effects and events are LumoraCore's. `Model/Events.swift` adds what only the engine
needs: `TrackSettings`, `PlayedNote` and `StepSource`. `StepSource` is a closure `(trackID, absStep) -> [StepEvent]`: the web's `eventsAt`.

## What each Tone.js piece became

### Synth instruments (`instruments.ts` → `Voices/`)

Every patch keeps the web's oscillator, envelope, filter and level values. The building blocks
copy Tone's behaviour, not just its names: its envelope curves (linear attack, exponential
decay and release), Web Audio's biquad Q, FatOscillator's detune spread and gain, and FM/AM
modulation as Tone wires it.

| Instrument | Tone.js | Native |
|---|---|---|
| synth, strings | PolySynth(Synth, fatsawtooth) | `PolySynth` + fat saw `MultiOscillator` |
| organ, sparkle | PolySynth(Synth, custom partials) | `PolySynth` + `Wavetable` |
| pluck, brass | PolySynth(Synth) | `PolySynth` |
| house_piano, electric_piano, bell | PolySynth(FMSynth) | `PolySynth(.fm)` |
| pad | PolySynth(AMSynth) | `PolySynth(.am)` |
| synth_bass, live_bass, sub_bass, acid_bass, slap_bass | MonoSynth | `MonoSynth` (filter envelope, -24 dB rolloff) |
| saw_lead, square_lead, flute, whistle | MonoSynth + portamento, vibrato | `MonoSynth` (glide, 5.2 Hz vibrato) |
| kit_808 / 909 / live / disco | MembraneSynth, NoiseSynth, MetalSynth, clap bursts | `DrumKit`: `Membrane`, `NoiseHit`, `Metal`, `Clap`; the live kit's room is a Freeverb |
| tambourine, shaker, clap, cowbell, conga, rimshot, open_hat | per-hit Tone synths | `Percussion` |
| female_vocal, male_vocal, choir | `vocal.ts` formant voice | `FormantVoice` (saw + breath through 4 formant bandpasses, vowels from `vowels.ts`) |

PolySynth has 16 voices and steals the oldest note when they run out.

### Sampled instruments (`samples.ts` → `Samples/`)

The same smplr sources, downloaded once to `~/Library/Application Support/Lumora/Samples` by
`SampleCache` and played by a native `Sampler` (32 voices, loop points, release, per-region
lowpass). The synth patch plays until the samples are in, and again if a download fails.

| Instrument | Source |
|---|---|
| house_piano | Splendid Grand Piano, 5 velocity layers (from smplr 1.3.0) |
| electric_piano | Wurlitzer EP200 (SFZ) |
| organ, strings, brass, bell, live_bass, slap_bass, flute, whistle | MusyngKite soundfonts; loop points from the published loop data, and `string_ensemble_1-loop.json` for strings |
| kit_808, kit_909, kit_live, kit_disco | Drum Abuse machines: TR-808, TR-909, LinnDrum LM-2, LM-1 |
| tambourine, shaker, cowbell, conga, clap, open_hat, rimshot | single hits from the LM-2 and TR-909 |

Levels are the web's: smplr's channel volume, soundfont boost and velocity curve, times each
instrument's level from `samples.ts`.

### Effects (`Fx` → `Effects/Inserts.swift`, the master bus)

| Fx field | Tone.js | Native |
|---|---|---|
| distortion | Distortion | `Distortion`: Tone's waveshaper curve and wet mapping |
| filter | Filter (lowpass) | `ToneControl`: biquad lowpass, 150 Hz to 20 kHz |
| phaser | Phaser | `Phaser`: 10 allpass stages, Tone's frequencies, stereo |
| chorus | Chorus | `Chorus`: modulated delay, stereo |
| leslie (with tremolo and auto-pan) | Vibrato + Tremolo + AutoPanner | `Leslie`: one rotor drives all three |
| reverb (send) | Reverb (convolution, decay 3.2 s, pre-delay 20 ms) | Apple Reverb2, decay 3.2 s, pre-delay 20 ms |
| delay (send) | FeedbackDelay (dotted 8th, feedback 0.38) | `AVAudioUnitDelay`, dotted 8th, feedback 38%, follows tempo |
| master | Compressor (-16 dB, 3:1), Limiter (-1 dB) | AUDynamicsProcessor, AUPeakLimiter and the main mixer at -1 dB |

Inserts run drive → filter → phaser → chorus → leslie and switch off below 0.01, so a track with
no effects is left dry.

## Still short of "as good"

None of these have been listened to yet. Everything above is checked by measurement on
offline renders, not by ear.

- **Reverb character.** Reverb2 is an algorithmic reverb, not Tone's noise-impulse convolution.
  Its tail now decays at about 3 s, close to the web's 3.2 s, but its colour and level against
  the dry signal need an A/B by ear.
- **Compressor ratio.** AUDynamicsProcessor has no ratio setting. Its headroom (10 dB) stands in
  for Tone's 3:1, which is close but not the same curve.
- **Limiter.** AUPeakLimiter has no ceiling setting and holds samples, not the peaks between them, so
  the ceiling comes from the main mixer's volume after it: -2.5 dB, which keeps true peaks under -1 dB.
  The mix's make-up sits before it, on a mixer whose volume glides: the limiter is driven 12 dB harder
  than it was and that mixer takes off what the song doesn't need.
- **Tempo ramps.** The web ramps tempo over 0.4 s (`transport.bpm.rampTo`). Here a change lands at
  the next step, as the brief asked. Big jumps will sound more sudden.
- **Ducking** happens per track, before the sends. The web ducks its final output, after the
  limiter. So here a reverb or delay tail already ringing isn't ducked, and the compressor sees
  the quieter mix and squeezes it less. The measured dip is still 8 to 12 dB. Ducking the master
  output exactly needs a small custom `AUAudioUnit` after the limiter.
- **Levels** are now set by the automatic mix, not by the web's tuned values: the engine brings every
  instrument to one loudness in each role it plays (`InstrumentLevel`, a table that `lumora-measure
  --calibrate` prints), with
  its recordings matched to its synth patch inside the instrument so the two swap without a jump, and the
  app places each part by its role (`Mix` in LumoraStudio). Checked by measurement on eighteen songs
  (`mac/mix-check.sh`); nobody has listened yet.
- **Five Wurlitzer `.m4a` files** upstream can't be decoded by Core Audio (db4f, g4pp, f2f, g4ff,
  ab3f). The loader tries `.ogg` first, as Chrome does, and falls back to `.m4a`; any region still
  missing is played by its nearest neighbour.
- **Memory.** Samples are stored as Float16, cut at 6 s with a 50 ms fade. That's about 55 MB on
  disk for everything and less in memory, but long piano notes lose their very end.
- **Not done from the code review** (thermo-nuclear, on the first draft): loaded banks arriving as an
  ordinary instrument swap instead of their own slot; `Percussion` as one small type per sound;
  `DelayLine` as a `~Copyable` type that frees itself; one table per instrument instead of
  switches in four files; and splitting the master bus out of `AudioEngine.swift`. None changes
  what you hear. They're cleanups.
- **Realtime path untested by ear.** The app has run it silenced (the 10 ms timer, the note feed, the
  energy and the clock all worked). Nobody has listened to it yet, and changing the output device or
  App Nap while it plays hasn't been tried.

## Tests

- **Timing:** sample-accurate onsets with no drift at 120 bpm, at an odd tempo (137), across a tempo
  change, bar-aligned `nextBar`, and stop/replay from bar 0.
- **Energy:** the meter against a slow, literal version of the web's analyser; the ducking divided out;
  up with the music and down after it, 60 readings a second; a silent engine renders zeros; the early feed and
  the clock anchor; steps missed while the sound was stopped are skipped.
- **Mixing:** ducking depth and timing, volume and mute, the played-note feed, live track changes,
  and the disco loop rendering cleanly.
- **Instruments:** every instrument's synth patch sounds, stays finite and doesn't clip; drum kits
  play every hit; release; pitch; the singer's vowels.
- **Effects:** every insert changes the sound (and in stereo where it should); reverb and delay leave
  a tail; effects switched off leave the sound dry.
- **Samples:** the cache downloads once, works offline, shares concurrent downloads and retries
  failures; key ranges, SFZ and note names parse; the sampler plays the right pitch and loops. With
  `LUMORA_SAMPLE_TESTS=1`, every sampled instrument downloads and sounds.
