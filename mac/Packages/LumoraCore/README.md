# LumoraCore

Layer 1 of the native Mac app (see `mac/NATIVE-PLAN.md`): the song, the music theory, the patterns, the offline
rules and the saved songs, ported from the web app's TypeScript. It uses Foundation only, targets macOS 27 and
Swift 6, and is tested with Swift Testing.

```bash
cd mac/Packages/LumoraCore && swift test
```

## What's in it

| File | Ported from | What it gives you |
| --- | --- | --- |
| `Schema.swift` | `song/schema.ts` | `Song`, `Track`, `Fx`, `ChordSlot`, `Op`, `Intent`, `SongCommand`, `MelodyTake`, `TakeSummary`, `IntentRequest`, `IntentResponse` and the enums (`Role`, `Instrument`, `Pattern`, `Rate`, `Action`). Their JSON matches the web app's field for field, so saved songs and Claude's structured output decode unchanged. Decoding checks what zod checks (see below), through two property wrappers on the synthesized Codable: `@Nullable` (the key must be there, null is fine, nil encodes as null: zod's `.nullable()`) and `@WholeNumber` (an `Int` read from any JSON number with no fraction and \|x\| ≤ 2^53−1: zod's `.int()`), with `@NullableWholeNumber` for an `Int?` that is both. |
| `Model.swift` | `song/model.ts` | `Song.empty()`, `song.loopBars`, `track.sungLyrics(takes:)`, `styles` and `style(named:)` |
| `Theory.swift` | `song/theory.ts` | `Key`, whose `mode` is a `Mode` enum (its raw value is the web app's word, so the JSON is the same), with `Mode.scale`; `parseChord`, `parseKey`, `keyName`, `chordNotes`, `voiceChord`, `chordMover(from:to:)`, `spellPitchClass`, `midiName`, `midiToHz`, `hzToMidi` |
| `Ops.swift` | `song/ops.ts` | `applyOps(song, ops, takes:)` → `ApplyResult` (song, record request, warnings); `Track(role, id:)` (makeTrack) and `track.with { … }`; `attachTake`, `toggleMuted`, `togglePlaying`, `findTrack`, `uniqueId` |
| `Patterns.swift` | `song/patterns.ts` | `Arrangement(song:takes:)`, whose `events(for:at:)` gives a track's `StepEvent`s (notes and drum hits) for one 16th step, and `chord(at:)`. The free functions `eventsAt` and `chordAt` do the same in one call. Build an `Arrangement` once per song change: it voices every chord up front, and works out each of the song's tracks once (its compiled rhythm, its take and how far that take moves, its humanize salt) instead of on every step. A track that isn't in the song, or differs from the song's copy, still plays right: its part is worked out on the spot. |
| `Sections.swift` | (none: added after the port) | A song's form. `Section` (name, bars, the tracks that sit out) and `SongForm` (the sections in order, and `looping`, the place of one to stay on), kept in `song.form`; nil is one loop, which is read, played and written exactly as before. `Timeline(song)` lays the sections out in bars and says where a step falls; `arrangeSong(song, seconds:)` makes a song from the loop by rule (intro, verses, choruses, a breakdown, an outro, each the loop with parts left out); `songSeconds`. The ops are `set_sections`, `arrange_song` and `loop_section`; after any edit `applyOps` keeps the form true to the tracks, so something plays in every section. |
| `LocalParser.swift` | `intent/localParser.ts` | `parseLocally(transcript, song:, context:)` → `Intent`, the offline rules; `extractProgression`, `parseSongCommand` |
| `Describe.swift` | `ui/describe.ts` | `describeOp(op, before:, after:)` → `JSONValue`, for the JSON panel |
| `JSONValue.swift` | (none) | `JSONValue`: JSON whose objects keep their key order, as JavaScript's do. `.text` prints it and `JSONValue(parsing:)` reads it. JSONEncoder and JSONSerialization don't keep key order. |
| `TapTempo.swift` | `input/tapTempo.ts` | `TapTempo`, a value type: `tap(at: ms)`, `reset()` |
| `Library.swift` | `app/library.ts` | `SongLibrary(store:)`; the `KeyValueStore` protocol with `JSONFileStore` (one JSON file per key in Application Support: `JSONFileStore.applicationSupport()`) and `MemoryStore` for tests; `importWebSongs(json)` to bring over the web app's songs |
| `Session.swift` | `app/session.ts` | `@MainActor Session`: the song, the takes and the conversation; `subscribe` to hear every change |
| `SongDocument.swift` | `app/songDocument.ts` | `@MainActor SongDocument`: which kept song is open, its name, autosave 400 ms after an edit. Takes a `Scheduler` (`MainActorScheduler` by default) and a clock, so tests drive time by hand. |
| `JSMath.swift`, `JSText.swift` | (none) | JavaScript's `Math.sin`, string and regex behaviour, so the port computes exactly what the web app computes. That includes `toLowerCase`, whose final sigma Swift's `lowercased()` gets wrong. |

The saved-song keys are the web app's (`music-maker.songs`, `music-maker.open`), stored as
`music-maker.songs.json` and `music-maker.open.json`. A web app's localStorage value for `music-maker.songs`
can be passed to `importWebSongs` as is.

## Parity with the web app

The bar was that LumoraCore computes what the web app's TypeScript computed. Before the web app was removed
(`03a3162` is the last commit that has it), a script ran its code over a broad set of cases and wrote the
results as JSON into `Tests/LumoraCoreTests/Golden/`. The golden tests (`GoldenTests.swift`) run the same cases through Swift and compare the JSON exactly. The script is gone with the web app, and the goldens are now snapshots Swift owns (see "Re-recording the goldens"). The cases cover:

- **theory**: 843 chord symbols, 152 key spellings, key changes between 18 keys for 42 chords, voice
  leading at 14 registers, names and frequencies
- **ops**: 411 op lists applied to four songs with and without takes, with how each op is described; the
  helpers; makeTrack
- **patterns**: 401 tracks covering every role and pattern (plus rates, octaves, rhythm overrides and sung takes on every part that
  can play one), with the events at every step of two loops, far into the song and before it
- **parser**: 400 sentences (every string quoted in `localParser.test.ts`, the video's session, the spike's
  voice commands and more), each said in five song contexts; eight conversations replayed sentence by sentence
- **validation**: 1,028 cases: every schema fed its sample and mutations of it (missing, null, wrong-type,
  out-of-range and over-long fields), checked against what zod accepts and outputs; stored songs read back
- **misc**: tap tempo runs, song names

The web app's tests for the Core modules are ported too: `SongTests`, `LocalParserTests`,
`LibrarySessionTests` (library, session, tap tempo, describe) and `SongDocumentTests`. The tests for
`microphone.ts`, `pitch.ts` and `speech.ts` belong to the Input layer.

### Re-recording the goldens

The script that first wrote them (`scripts/core-golden.ts`) ran the TypeScript, and went with it. The goldens
now pin LumoraCore to what it computes today, and the Swift tests can rewrite them. After changing behaviour on
purpose:

```bash
cd mac/Packages/LumoraCore
swift test                    # the golden cases the change breaks fail
LUMORA_RECORD=1 swift test    # writes what Swift computes now over the values that don't match
git diff --stat               # read what moved before committing it
swift test                    # passes against the new goldens
```

How a record run behaves:

- **It rewrites only what doesn't match.** A value that passes its comparison is left alone, and the rest of
  the file is kept byte for byte. A record run with no change in behaviour changes nothing, and a real change
  shows in `git diff` as the lines of the cases that moved. Numbers compared within a tolerance (`midiToHz`,
  `hzToMidi`) are kept while they are within it.
- **It prints what it did**: `[record] patterns.json: 41 values recorded`. Nothing printed means nothing
  written.
- **A recorded value is not a checked value.** Recording makes the tests pass whatever the code does, so the
  diff is the review: read it.
- **`--filter` narrows it**: `LUMORA_RECORD=1 swift test --filter PatternsGoldenTests` records only what those
  tests check.
- **Inputs are never rewritten**, only expected values. To add a case, add a line to the golden file by hand
  with its inputs and `null` for each expected value, then record.
- New values are written the way JavaScript wrote the old ones (`1e-7`, not `1e-07`), with an object's keys in
  the order the golden already has them, and any new keys after those.

The recorder is the `GoldenRecorder` target of this package (`Sources/GoldenRecorder`). It is test support,
shared with LumoraInput and LumoraIntent; the app doesn't link it. `GoldenRecorderTests` tests it.

This unblocks two things that were waiting on it, neither done yet:

- fixing the TypeScript bugs listed below that the goldens pin, such as `parseKey("D Minor")`: fix, record,
  review the diff;
- dropping `JSMath` and `JSText.swift`'s `JS` helpers where matching JavaScript to the last bit no longer matters. Recording with
  Darwin's `sin` in place of `JSMath.sin` would show exactly which velocities move.

The first goldens were made on Apple silicon with Node 22, which matters for `Math.sin` (next section).

### Floating point

- **`Math.sin`**: the humanize and arpeggio "random" values come from `sin`. V8 doesn't use the system's
  `sin`. It uses its own port of fdlibm, which clang compiles with fused multiply-adds on arm64. Darwin's
  `sin` differs from it in the last bit on about 3.5% of inputs, enough to change a velocity in the goldens.
  `JSMath.sin` is that fdlibm port with the same fused multiply-adds, and it matched node on all 1.78 million
  inputs tried. On an Intel Mac, node wouldn't fuse, so goldens made there would differ.
- **`pow` and `log2`**: `midiToHz` and `hzToMidi` can differ from node's in the last bit, so the goldens
  compare them to within a millionth of a cent. Nothing downstream depends on those bits.

## Deliberate differences from the web app

- **Whole numbers in takes.** zod accepts any number for a note's `step`, `len` and `midi`, a take's `bars` and
  `startBar`, and a take summary's `bars` and `notes`. Swift keeps them as `Int` and refuses fractions. The
  recorder only ever writes whole numbers, so no real take is refused.
- **Length limits count code points.** zod 4.6's `max()` counts code points, not JavaScript's UTF-16 length
  (1,001 🎹 pass `max(2000)`). LumoraCore counts the same way. Song names are still cut in UTF-16 units, as
  `songName` cuts them.
- **Words for a take** arrive through a `TakeHandle` (from `addTake`) rather than the take object, since Swift
  takes are values. As in the web app, words that come after another song was loaded are dropped, and so are
  second words for the same take.
- **Mac wording.** A full disk reads "The disk is full" (web: "Browser storage is full"), any other write
  failure "Can't save songs on this Mac" (web: "Can't save in this browser").
- **A failed save isn't forgotten.** The web app counts a song as saved before it knows, so a save that fails is only
  made up for by the next edit. Here the song still needs saving: it's tried again every 10 seconds and by every later
  flush (quitting, leaving the app). Until it's saved it stays open: opening or starting another song says why it
  won't, and quitting asks first. The warning comes again if saving works and then fails once more. A list damaged
  while the app runs is moved aside then, not at the next launch.
- **Saving a song leaves the others alone.** Their JSON is written back as it was, fields this version doesn't know
  included; the web app writes back only what it read. The song being saved does lose such fields. The list is read
  into memory once and again only when what's stored has changed, so a large library doesn't slow every save.
- **`importWebSongs`** is new: it adds the web app's songs, keeping the Mac's own copy when an id is in both.
- **Half an emoji.** A song name is cut to 60 UTF-16 units. When the cut falls inside an emoji, JavaScript keeps
  the lone half, but a Swift `String` can't hold one, so it becomes U+FFFD. The goldens can't see this
  difference: their reader makes the same replacement.

## TypeScript bugs found while porting (carried over, and pinned by the goldens)

The Swift code matches the TypeScript on all of these, unless the entry says otherwise.

- `parseKey("D Minor")` gives D **major**: the mode word is only recognised in lower case
  (`parseKey("D minor")` is right).
- `strike()` in `patterns.ts` throws on an empty `steps` string. It can't be reached today, because
  `sanitizeTrack` turns an empty string into `null`.
- `word in SCALES` (`theory.ts`) and `isStyle` (`localParser.ts`, `s in STYLES`) use JavaScript's `in`, so
  names inherited from `Object.prototype` count. `parseKey("C constructor")` returns a key whose mode is
  "constructor" and which has no scale, and `isStyle("toString")` is true. Swift treats those words as
  unknown. The goldens have no such inputs.
- `Session.setLyrics` drops a second lyrics update for the same take, because the take object it holds has
  been replaced by then. In Swift it returns the take's new handle, for words that come later.
- `library.ts` counts songs it can't read as no songs, so the next save replaces them. In Swift an entry that can't
  be read is written back as it was, and a list that can't be read isn't written over: `SongLibrary.check()`, called
  at launch, moves it aside and says where.
- The warning for an op on a missing track prints `no track 'null'` when the op names the track only through
  `track.id`.
