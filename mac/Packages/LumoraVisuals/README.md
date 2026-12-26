# LumoraVisuals

Layer 5 of [`mac/NATIVE-PLAN.md`](../../NATIVE-PLAN.md): the pink tunnel from the web app's `src/visuals/tunnel.ts` (Three.js with
UnrealBloom), rebuilt in Metal. The web app was removed; `03a3162` is the last commit that has it. Swift 6, macOS 27.

It flies down a glowing pink tunnel whose floor is a road. The road is time: every note of the song sits on it
ahead of a bright line, in its part's lane and color, as long as it lasts, and meets the line as it sounds. Thin
lines mark the beats and strong ones the bars. Each chord's name stands beside the road at the bar it starts on,
and the one sounding now is written on the glass. A section is a place: it tints the tunnel its own colour, the
next one comes as a gate across the road with its name on it, and the top of the glass says which bar of it this
is ("Verse · bar 3 of 8") over a pip for every bar.

A change waiting for its bar line is seen coming: a bright line across the road where it lands, and beyond it
what it adds as ghosts, fainter and see-through, solid once it lands. While someone sings, their pitch leaves a
trail rising from the line (`TunnelInput.sing`), across the whole road and not yet in the sung part's lane.

The one scene has two looks (`TunnelInput.setLook`). *Studio*, for making, is all of the above with each part's
name on its lane, and a click on a lane is reported with its part (`TunnelView`'s `onClick`). *Stage*, for the
projector, has nothing written and more glow.

 Rings rush past and pulse on the kick, snares and claps throw sparks,
the colors shift with the music's energy, and it all blooms.

## Using it

```swift
import LumoraCore
import LumoraVisuals

let input = TunnelInput()

// In SwiftUI:
TunnelView(input: input).ignoresSafeArea()

// The road: the score the engine plays, and where the song is as heard, asked once a frame.
input.show(Score(song: song))
input.show(Score(song: edited), .waiting(step: 64)) // a change waiting for a bar line: drawn from that bar on
input.show(Score(song: edited), .landed(step: 64))  // each thing the engine reports (`onArrival`) is passed on
input.followPosition { engine.heardPosition(atHost: $0) } // steps and parts of a step; nil while stopped

// From the audio engine's scheduler thread:
input.setTempo(122)
input.followEnergy { 0.4 } // 0–1, how loud the music is right now; asked once a frame
input.play(TunnelNote(role: .chords, sound: .pitched([57, 60, 64]), velocity: 0.8, duration: 0.3, time: hostTime))
input.play(TunnelNote(role: .drums, sound: .hit(.kick), velocity: 1, duration: 0.1, time: hostTime))
```

**The road** is a pure function of the score and the position. Nothing is fed to it as it plays: it asks the score
for the notes of the eight bars ahead of the line and the eight behind (once per bar), draws each its distance ahead, and
fires the kick pulse and the sparks in the frame the position crosses a hit. So what is seen is what is heard, a
stopped song keeps its road, and a jump moves the road without firing what it passed over.

Which score plays from which step is the engine's to say (`Arrival`, in LumoraCore): at once, waiting for a bar
line, or landed on one. The road keeps every score still on it, each from its step, so a change that has landed
but isn't heard yet, one held back by a take, and a jump are all drawn as they sound. Lanes are the parts of every
score on the road; a part that leaves gives up its lane once its last bar is eight bars behind. A note is kept
until it ends, up to eight bars after it began.

**Played notes** (`play`) are the older way in, kept for a source with no score (the demo's loop): each launches a
block down the lane as it sounds. The app doesn't use it. A `TunnelNote` has LumoraCore's `Role` and `DrumHit`.

`time` is host-clock seconds (`CACurrentMediaTime()`; `AVAudioTime.seconds(forHostTime:)` converts an audio
timestamp). The engine can post notes early, as it schedules about 100 ms ahead: the tunnel holds each one until
the frame that reaches the screen when it sounds. A note more than 250 ms late is dropped, not drawn, so notes
queued while the window was hidden don't all launch at once when it comes back.

Every value is clamped where it comes in: velocity and energy to 0–1, duration to 0 or more, tempo to 20–400 bpm.
The inbox holds at most 1024 notes and drops the oldest past that.

**Which thread.** Post from any thread, but not from inside an audio render callback: posting takes a lock and can
allocate. The engine's scheduler thread, which already works ahead of the audio, is the place.

## How it's built

| File | What it does |
|---|---|
| `Inputs.swift` | The public input types. |
| `TunnelInput.swift` | The thread-safe inbox (a `Mutex`), where every value is clamped, and when notes are released. |
| `Layout.swift` | The tunnel's dimensions and pool sizes, shared by the simulation, the scene and the shaders. |
| `Highway.swift` | The road: a score and a position → the notes ahead, their lanes, the lines, what crossed the line, and what is written: the signs ahead, the chord sounding, the bar of the section. Pure. |
| `HighwaySigns.swift` | Drawing what is written: chord names beside the road, section gates, and the chord and bar count on the glass. |
| `Labels.swift` | Words: a `Label` (a word or a rectangle, in the tunnel or on the glass) and the texture each word is drawn into once, with CoreText. |
| `VoiceTrail.swift` | The pitch being sung over the last moments, as a trail rising from the line. |
| `NoteMapping.swift` | A played note → a kick, sparks, or blocks: position by pitch, color by role, size by duration. Pure. |
| `TunnelSimulation.swift` | Rings, blocks, sparks and drifters, stepped on the CPU, with frame-rate-independent easing. No Metal. |
| `TunnelScene.swift` | The simulation → the instances the GPU draws, within fixed maximums. |
| `FrameClock.swift` | Display-link times → capped steps, restarted after a pause. |
| `ShaderTypes.swift` | The structs the GPU reads, field for field with their MSL twins (tests pin their strides). |
| `TunnelRenderer.swift`, `Shaders.swift` | Metal: the scene in 4× MSAA HDR, bloom, composite to an sRGB drawable. The shader source takes its constants from Swift. |
| `BloomKernel.swift` | UnrealBloomPass's mip sizes and Gaussian kernels. |
| `TunnelView.swift`, `TunnelStats.swift` | `TunnelView` (SwiftUI) over `TunnelMTKView` (the `MTKView`), and its once-a-second stats. |
| `TunnelOffscreen.swift` | The tunnel without a window, stepped at a fixed rate, for captures and tests. |

**Rendering.** One pass draws the background cloud, the boxes (instanced), the lane, the rings (instanced annuli)
and the sparks (points) into a 4× multisampled `rgba16Float` target. The multisample color and depth are
`memoryless`, so they live only in tile memory and are resolved, never stored. Bloom is a port of three r187's
UnrealBloomPass: a luminance high pass at half size, five mips of separable Gaussians (kernels 6–22 texels), and a
composite that adds them back at 3 × strength × 0.6. Colors follow three's pipeline: hex colors decode from sRGB to
linear, everything is lit in linear, and the drawable's `bgra8Unorm_srgb` format encodes the result.

**Big windows.** The scene renders at no more than a 4K frame's worth of pixels and is scaled up in the composite;
the tunnel is soft and bloomed, so a 6K window doesn't need 20 million shaded pixels a frame.

**The main thread.** `MTKView` draws on the main thread. Each frame steps the simulation and encodes about a dozen
small passes: around 0.2 ms. The renderer keeps three frames of buffers, hands them out itself and takes each back
when the GPU finishes with it; if the GPU still holds all three, the view skips the frame instead of waiting. If
Metal can't start, the view logs why and stays empty.

**Frame rate.** The view runs at its screen's highest refresh rate and updates it when the window moves to another
screen.

**Pausing.** The view stops its display link whenever its window isn't visible (minimized, hidden, or fully covered,
from `NSWindow.occlusionState`), and restarts its clock on the way back so nothing jumps.

**Easing.** Every effect scales with real elapsed time. tunnel.ts shrank far blocks and eased the energy by a fixed
fraction per frame, which assumed 60 Hz; here the same curves come out at 60, 120 or 144 Hz.

### Measured on this Mac (M1 Max, 2026-12-20)

`TunnelDemo --stats --fill` on an LG 4K display at 2× (a 6016 × 3260 drawable, 60 Hz):

| | |
|---|---|
| Frame rate | 60.0 fps, no skipped frames |
| GPU per frame | 5.5 ms (of the 16.7 ms budget) |
| Main thread per frame | 0.2 ms stepping and encoding, 0.05 ms waiting for a drawable |
| Process CPU | about 5% of one core (including the demo's loop feeder and SwiftUI) |
| Minimized | 0.2% of a core: no frames drawn; resumes at 60 fps when restored |

One early run, while the machine's load average was over 200 (other builds), showed about 8 ms per frame on the
main thread; it didn't come back in later runs.

## Differences from tunnel.ts

- **No camera roll.** tunnel.ts set `camera.rotation.z` and then called `lookAt`, which overwrote it, so the web
  tunnel never rolled. This one doesn't either.
- **Frame-rate independent** easing (above).
- **Seeded randomness** for sparks and drifters, so captures and tests repeat exactly. The live view seeds from the
  clock.
- **4× MSAA.** The web version's `antialias: true` did nothing once EffectComposer drew into its own targets.
- Chords show their two *lowest* notes; the notes are sorted first instead of trusting the order they came in.

## The demo, and captures for review

`TunnelDemo` plays a synthetic 16-bar disco loop at 122 bpm into the tunnel (kick on every beat, claps on 2 and 4,
offbeat hats, chord stabs, octave bass, a sixteenth-note arp from bar 5, a lead from bar 9), posting each step
100 ms early from a background queue, as the audio engine will.

```bash
cd mac/Packages/LumoraVisuals
swift run -c release TunnelDemo                       # a window; stats in the corner
swift run -c release TunnelDemo --stats --fill        # fill the screen; print stats and CPU use each second
swift run -c release TunnelDemo --stats --pause-test  # minimize from 8 s to 14 s; drawing stops
swift run -c release TunnelDemo --capture captures --size 1920x1080 --stills 2.5,9.84,16.5 --clip 10
swift run -c release TunnelDemo --capture captures --stills 6.1 --say "make it disco" --say "D minor 7, two bars, into F major 7, into G" --say "add a bass" --say "add drums"
```

With `--say`, the capture is of the song those sentences make (the offline rules read each in turn), on the road.

`--capture` renders offscreen at a fixed 60 fps of simulated time and needs no window: PNG stills at the given
seconds, and with `--clip`, an H.264 `tunnel.mp4`. The same options always give the same frames. `captures/` is
git-ignored.

The demo opens its window with AppKit, not a SwiftUI `WindowGroup`: launched from a terminal behind another app,
SwiftUI never created the window (the launch bug the shell spike found). `--fill` also floats the window, since a
terminal-launched app can't take focus and a covered window rightly stays paused.

## Tests

```bash
swift test
```

The tests cover the note-to-instance mapping against tunnel.ts's numbers (positions, colors, sizes, speeds, which hits
do what), the simulation (block lifetimes, ring wrapping, kick decay, determinism), the frame timing (clock, capped
steps, restart after a pause, easing at 30–144 Hz, note release and staleness, the input's capacity and clamping), the
scene's render size, the bloom kernels, and the strides of the structs the GPU reads. Two smoke tests compile the shaders and render real frames on the GPU.

## Left for later

- Wire into `mac/project.yml` and the app at the end of the layer, as the plan says.
- The demo's clip writer uses `AVAssetWriterInputPixelBufferAdaptor`, deprecated in macOS 27 in favour of
  `AVAssetWriter.inputPixelBufferReceiver(for:pixelBufferAttributes:)` (six warnings, demo only).
